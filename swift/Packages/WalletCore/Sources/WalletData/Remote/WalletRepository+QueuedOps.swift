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
    sendInBackground(sync)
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
    sendInBackground(sync)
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
    sendInBackground(sync)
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
    sendInBackground(sync)
  }

  /// Deletes several rows in one action.
  func queuedDeleteMany(_ ids: [String], sync: LedgerSync) async throws {
    let bases = await sync.current.transactions.compactMapValues { $0.updatedAt }
    try await sync.enqueue(LedgerBuilders.deleteGroup(ids: Array(Set(ids)), creditId: nil, bases: bases))
    sendInBackground(sync)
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
    if paidAny { sendInBackground(sync) }
    return paidAny
  }

  /// Rewrites a deferred purchase after its grace or term changed, in one action: the credit
  /// header, every installment that stays (with the updatedAt last seen), new installments
  /// for extra months, and deletes for the ones past the new term.
  func queuedReschedule(
    creditKey: String, _ d: TransactionDraft, grace: Int, term: Int, schedule: [Date], parts: [Double],
    siblings: [Transaction], credit wc: WalletCredit?, sync: LedgerSync
  ) async throws {
    let uid = try requireUser()
    let now = Date.now
    let ledger = await sync.current
    let base = ledger.credits[creditKey]?.updatedAt ?? wc?.updatedAt
    var header = wc ?? WalletCredit(
      id: creditKey, userId: uid, transactedAt: d.transactedAt, graceMonths: grace, termMonths: term,
      createdAt: now, updatedAt: now)
    header.transactedAt = d.transactedAt
    header.graceMonths = grace
    header.termMonths = term
    var items: [LedgerItem] = [
      LedgerItem(entity: .credit, op: .upsert, id: creditKey, base: base, row: LedgerItem.creditRow(header))
    ]
    var shown: [Transaction] = []
    for i in 0..<term {
      var row = d
      row.description = CreditDescription.prefixed(current: i + 1, total: term, note: d.description)
      row.transactedAt = schedule[i]
      row.value = parts[i]
      row.creditId = creditKey
      if i < siblings.count {
        row.transferGroupId = siblings[i].transferGroupId
        let kept = LedgerBuilders.saveTransaction(
          id: siblings[i].id, userId: uid, draft: row, base: siblings[i].updatedAt, now: now).row
        items.append(
          LedgerItem(entity: .transaction, op: .upsert, id: kept.id, base: siblings[i].updatedAt,
                     row: LedgerItem.transactionRow(kept)))
        shown.append(kept)
      } else {
        row.transferGroupId = nil
        let added = rowFor(row, id: newId(), userId: uid, now: now)
        items.append(LedgerItem(entity: .transaction, op: .upsert, id: added.id, row: LedgerItem.transactionRow(added)))
        shown.append(added)
      }
    }
    for s in siblings.dropFirst(term) {
      items.append(LedgerItem(entity: .transaction, op: .delete, id: s.id, base: s.updatedAt))
    }
    try await sync.enqueue(LedgerAction(label: "reschedule credit", items: items), transactions: shown, credits: [header])
    sendInBackground(sync)
  }

  /// Balance adjustment: one row on the device. The "Adjustment" category and tag are
  /// looked up first; they are created on the server only the first time (needs a connection then).
  func queuedAdjust(_ leg: Leg, delta: Double, label: String, sync: LedgerSync) async throws {
    let uid = try requireUser()
    let categoryId: String
    if let c = try await categories().value.first(where: { $0.name == label }) {
      categoryId = c.id
    } else {
      categoryId = try await createCategory(name: label).id
    }
    let tagId: String
    if let t = try await tags().value.first(where: { $0.name == label }) {
      tagId = t.id
    } else {
      tagId = try await createTag(name: label).id
    }
    let row = rowFor(
      TransactionDraft(
        accountId: leg.accountId, cardId: leg.cardId, categoryId: categoryId, tagId: tagId, description: label,
        transactedAt: .now, value: delta),
      id: newId(), userId: uid, now: .now)
    try await sync.enqueue(
      LedgerAction(label: "balance adjustment", items: [
        LedgerItem(entity: .transaction, op: .upsert, id: row.id, row: LedgerItem.transactionRow(row))
      ]),
      transactions: [row])
    sendInBackground(sync)
  }
}
