import Foundation
import WalletCore

/// The queued path of the operations that write several rows. Each one becomes a
/// single action, so the server applies all of its rows or none, and the device
/// shows the result at once. Used only while a device ledger is attached.
extension WalletRepository {
  private func newId() -> String { UUID().uuidString.lowercased() }

  private func rowFor(_ draft: TransactionDraft, id: String, userId: String, now: Date) -> Transaction {
    LedgerBuilders.saveTransaction(id: id, userId: userId, draft: draft, base: nil, now: now).row
  }

  /// A deferred purchase: the credit header and one installment per month.
  func queuedDeferred(
    _ d: TransactionDraft, grace: Int, termMonths: Int, parts: [Double], schedule: [Date], sync: LedgerSync
  ) async throws {
    let uid = try requireUser()
    let now = Date.now
    let creditId = newId()
    let note = d.description?.trimmingCharacters(in: .whitespacesAndNewlines)
    let credit = WalletCredit(
      id: creditId, userId: uid, transactedAt: d.transactedAt, graceMonths: grace, termMonths: termMonths,
      description: (note ?? "").isEmpty ? nil : note, createdAt: now, updatedAt: now)
    var rows: [Transaction] = []
    for i in 0..<termMonths {
      var row = d
      row.description = CreditDescription.prefixed(current: i + 1, total: termMonths, note: d.description)
      row.transactedAt = schedule[i]
      row.value = parts[i]
      row.ignore = true
      row.creditId = creditId
      rows.append(rowFor(row, id: newId(), userId: uid, now: now))
    }
    let built = LedgerBuilders.deferredPurchase(credit: credit, installments: rows)
    try await sync.enqueue(built.action, transactions: built.rows, credits: [built.credit])
    _ = await sync.sync()
  }

  /// Both legs of a transfer.
  func queuedTransfer(from source: Leg, to target: Leg, amount: Double, at date: Date, sync: LedgerSync) async throws {
    let uid = try requireUser()
    let now = Date.now
    let group = newId()
    let out = rowFor(
      TransactionDraft(
        accountId: source.accountId, cardId: source.cardId, description: Self.transferDescription,
        transactedAt: date, value: -amount, transferGroupId: group),
      id: newId(), userId: uid, now: now)
    let into = rowFor(
      TransactionDraft(
        accountId: target.accountId, cardId: target.cardId, description: Self.transferDescription,
        transactedAt: date, value: amount, transferGroupId: group),
      id: newId(), userId: uid, now: now)
    let built = LedgerBuilders.transfer(outflow: out, inflow: into)
    try await sync.enqueue(built.action, transactions: built.rows)
    _ = await sync.sync()
  }

  /// Rewrites both legs of a transfer in one action.
  func queuedUpdateTransfer(
    source: Transaction, target: Transaction, from s: Leg, to t: Leg, amount: Double, at date: Date, ignore: Bool,
    sync: LedgerSync
  ) async throws {
    func leg(_ row: Transaction, _ leg: Leg, _ value: Double) -> Transaction {
      var r = row
      r.accountId = leg.accountId
      r.cardId = leg.cardId
      r.transactedAt = date
      r.value = value
      r.ignore = ignore
      return r
    }
    let built = LedgerBuilders.updateTransfer(
      source: leg(source, s, -amount), sourceBase: source.updatedAt,
      target: leg(target, t, amount), targetBase: target.updatedAt)
    try await sync.enqueue(built.action, transactions: built.rows)
    _ = await sync.sync()
  }

  /// Deletes a row and, with [creditKey], every installment of that purchase, in one action.
  func queuedDeleteGroup(id: String, creditKey: String?, sync: LedgerSync) async throws {
    let ledger = await sync.current
    var ids = [id]
    if let creditKey, !creditKey.isEmpty {
      for t in ledger.liveTransactions where t.creditId == creditKey && !ids.contains(t.id) { ids.append(t.id) }
    }
    let bases = ledger.transactions.compactMapValues { $0.updatedAt }
    try await sync.enqueue(LedgerBuilders.deleteGroup(ids: ids, creditId: nil, bases: bases))
    _ = await sync.sync()
  }

  /// Deletes several rows in one action.
  func queuedDeleteMany(_ ids: [String], sync: LedgerSync) async throws {
    let bases = await sync.current.transactions.compactMapValues { $0.updatedAt }
    try await sync.enqueue(LedgerBuilders.deleteGroup(ids: Array(Set(ids)), creditId: nil, bases: bases))
    _ = await sync.sync()
  }

  /// Pays off credits early: per card, a transfer from the account to the card and the
  /// installments marked as paid by it, all in one action. Returns false when nothing is pending.
  func queuedPayOff(
    _ creditKeys: [String], fromAccount accountId: String, description: String, at date: Date, sync: LedgerSync
  ) async throws -> Bool {
    let uid = try requireUser()
    let now = Date.now
    let ledger = await sync.current
    var pendingByCard: [String: [Transaction]] = [:]
    for key in creditKeys {
      for t in ledger.liveTransactions where t.creditId == key {
        guard let card = t.cardId, t.paidByTransactionId == nil, !CreditLedger.isPaidThroughToday(t, today: date)
        else { continue }
        pendingByCard[card, default: []].append(t)
      }
    }
    var paidAny = false
    for (cardId, rows) in pendingByCard.sorted(by: { $0.key < $1.key }) {
      let amount = (-rows.reduce(0) { $0 + $1.value } * 100).rounded() / 100
      guard amount > 0 else { continue }
      let group = newId()
      let out = rowFor(
        TransactionDraft(
          accountId: accountId, description: description, transactedAt: date, value: -amount, transferGroupId: group),
        id: newId(), userId: uid, now: now)
      let into = rowFor(
        TransactionDraft(
          cardId: cardId, description: description, transactedAt: date, value: amount, transferGroupId: group),
        id: newId(), userId: uid, now: now)
      // The payment goes first: the installments point to it.
      var items: [LedgerItem] = [
        LedgerItem(entity: .transaction, op: .upsert, id: out.id, row: LedgerItem.transactionRow(out)),
        LedgerItem(entity: .transaction, op: .upsert, id: into.id, row: LedgerItem.transactionRow(into)),
      ]
      var shown = [out, into]
      for installment in rows {
        var paid = installment
        paid.paidByTransactionId = out.id
        items.append(
          LedgerItem(
            entity: .transaction, op: .upsert, id: paid.id, base: installment.updatedAt,
            row: LedgerItem.transactionRow(paid)))
        shown.append(paid)
      }
      try await sync.enqueue(LedgerAction(label: "pay off credits", items: items), transactions: shown)
      paidAny = true
    }
    if paidAny { _ = await sync.sync() }
    return paidAny
  }
}
