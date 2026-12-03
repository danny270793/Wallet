import Foundation

/// The ledger as the device sees it: the rows it knows plus the actions not yet
/// sent. Screens read this, so they show a change the moment it is made, online
/// or not. Pure value type: no network, no disk.
public struct LocalLedger: Codable, Sendable, Equatable {
  public var userId: String?
  /// When the server's copy was last downloaded. Nil until the first successful pull:
  /// until then the device copy is empty and must not stand in for the server.
  public private(set) var lastPulledAt: Date?
  public private(set) var transactions: [String: Transaction] = [:]
  public private(set) var credits: [String: WalletCredit] = [:]
  /// The server's copy of each row whose change was refused, so the user can compare.
  /// Optional so files saved before this field still load.
  public private(set) var serverCopies: [String: Transaction]?
  /// Actions waiting for the server, oldest first.
  public private(set) var outbox: [LedgerAction] = []

  public init(userId: String? = nil) { self.userId = userId }

  // MARK: Reading

  /// Rows the user sees: everything not deleted.
  public var liveTransactions: [Transaction] {
    transactions.values.filter { !deleted.contains($0.id) }.sorted { $0.transactedAt > $1.transactedAt }
  }

  /// Ids deleted on this device (the row stays until the server confirms).
  public private(set) var deleted: Set<String> = []

  /// Same as `wallet_accounts_with_balance`: every live row of the account, ignored ones included.
  public func accountBalance(_ accountId: String) -> Double {
    liveTransactions.filter { $0.accountId == accountId }.reduce(0) { $0 + $1.value }
  }

  /// Same as `wallet_cards_with_balance`: live rows of the card, leaving out credit installments.
  public func cardBalance(_ cardId: String) -> Double {
    liveTransactions.filter { $0.cardId == cardId && $0.creditId == nil }.reduce(0) { $0 + $1.value }
  }

  public var pendingCount: Int { outbox.filter { $0.status == .pending }.count }
  public var conflictCount: Int { outbox.filter { $0.status == .conflict }.count }

  /// Actions the engine may send now. A conflict waits for the user.
  public var readyActions: [LedgerAction] { outbox.filter { $0.status == .pending } }

  public func hasPendingChange(for id: String) -> Bool {
    outbox.contains { action in action.items.contains { $0.id == id } }
  }

  // MARK: Writing (applied here first, sent later)

  /// Applies [action] to what the screens see and queues it for the server.
  /// Each upsert carries the full row; `rows` are the values to show meanwhile.
  public mutating func enqueue(_ action: LedgerAction, transactions rows: [Transaction] = [], credits creditRows: [WalletCredit] = []) {
    for row in rows { transactions[row.id] = row; deleted.remove(row.id) }
    for row in creditRows { credits[row.id] = row }
    for item in action.items where item.op == .delete {
      if item.entity == .transaction { deleted.insert(item.id) }
    }
    outbox.append(action)
  }

  // MARK: What the server answered

  /// The server wrote the action. Rows deleted by it can go. [stamps] are the updatedAt the
  /// server gave each written row: the device adopts them as the row's version, and any change
  /// still waiting on that row is re-based on them, so it is not refused as "changed elsewhere".
  public mutating func markApplied(_ actionId: UUID, stamps: [String: Date] = [:]) {
    guard let action = outbox.first(where: { $0.id == actionId }) else { return }
    for item in action.items where item.op == .delete && item.entity == .transaction {
      transactions[item.id] = nil
      deleted.remove(item.id)
    }
    outbox.removeAll { $0.id == actionId }
    for (id, stamp) in stamps {
      if var row = transactions[id] { row.updatedAt = stamp; transactions[id] = row }
      if var credit = credits[id] { credit.updatedAt = stamp; credits[id] = credit }
      for i in outbox.indices {
        for j in outbox[i].items.indices where outbox[i].items[j].id == id && outbox[i].items[j].base != nil {
          outbox[i].items[j].base = stamp
        }
      }
    }
  }

  /// The server refused the action because these rows changed there. Nothing was written.
  /// [serverRows] are the server's current copies of those rows (a row missing from it was deleted there).
  public mutating func markConflict(_ actionId: UUID, ids: [String], serverRows: [Transaction] = []) {
    guard let i = outbox.firstIndex(where: { $0.id == actionId }) else { return }
    outbox[i].status = .conflict
    outbox[i].conflictIds = ids
    var copies = serverCopies ?? [:]
    for id in ids { copies[id] = serverRows.first { $0.id == id } }
    serverCopies = copies
  }

  /// The server's copy of [id] when it is a conflict, nil when the server no longer has the row.
  public func serverCopy(_ id: String) -> Transaction? { serverCopies?[id] }

  /// "Use the other version": show and keep the server's copy, and drop this change.
  public mutating func useServer(_ actionId: UUID) {
    guard let action = outbox.first(where: { $0.id == actionId }) else { return }
    for item in action.items where item.entity == .transaction {
      if let copy = serverCopies?[item.id] {
        transactions[item.id] = copy
      } else {
        transactions[item.id] = nil
      }
      deleted.remove(item.id)
      serverCopies?[item.id] = nil
    }
    outbox.removeAll { $0.id == actionId }
  }

  /// "Keep mine": send the action again without the base, so it overwrites the server.
  public mutating func keepMine(_ actionId: UUID) {
    guard let i = outbox.firstIndex(where: { $0.id == actionId }) else { return }
    for j in outbox[i].items.indices {
      outbox[i].items[j].base = nil
      outbox[i].items[j].restore = true
    }
    outbox[i].status = .pending
    outbox[i].conflictIds = []
  }

  /// "Use theirs": drop my action and bring back what the server has.
  public mutating func discard(_ actionId: UUID) {
    guard let action = outbox.first(where: { $0.id == actionId }) else { return }
    for item in action.items where item.entity == .transaction {
      deleted.remove(item.id)
    }
    outbox.removeAll { $0.id == actionId }
  }

  // MARK: Pulling

  /// Replaces the known rows with the server's, keeping what the user changed and has not sent yet.
  public mutating func merge(serverTransactions: [Transaction], serverCredits: [WalletCredit], now: Date = .now) {
    lastPulledAt = now
    let pending = Set(outbox.flatMap { $0.items.map(\.id) })
    var merged: [String: Transaction] = [:]
    for t in serverTransactions { merged[t.id] = t }
    for id in pending { if let mine = transactions[id] { merged[id] = mine } }
    transactions = merged
    var mergedCredits: [String: WalletCredit] = [:]
    for c in serverCredits { mergedCredits[c.id] = c }
    for id in pending { if let mine = credits[id] { mergedCredits[id] = mine } }
    credits = mergedCredits
  }
}
