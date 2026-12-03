import Foundation
import WalletCore

/// Builds the actions the repository queues. Pure functions: no network, no disk.
public enum LedgerBuilders {
  /// Insert (`base` nil) or update (`base` = the updatedAt last seen) of one transaction.
  public static func saveTransaction(
    id: String, userId: String, draft d: WalletRepository.TransactionDraft, base: Date?, now: Date,
    previous: Transaction? = nil
  ) -> (action: LedgerAction, row: Transaction) {
    let row = Transaction(
      id: id, userId: userId, accountId: d.accountId, cardId: d.cardId, categoryId: d.categoryId,
      tagId: d.tagId, description: d.description, transactedAt: d.transactedAt, value: d.value,
      ignore: d.ignore, percentage: d.percentage, transferGroupId: d.transferGroupId, creditId: d.creditId,
      createdAt: now, updatedAt: base ?? now)
    // Only the columns that differ from what the user saw are sent.
    let fields = previous.map { changedFields(from: $0, to: row) }
    let item = LedgerItem(
      entity: .transaction, op: .upsert, id: id, base: base, row: LedgerItem.transactionRow(row), fields: fields)
    return (LedgerAction(label: "transaction", items: [item]), row)
  }

  /// The columns whose value differs between [old] and [new], named as in `wallet_transactions`.
  public static func changedFields(from old: Transaction, to new: Transaction) -> [String] {
    var out: [String] = []
    if old.accountId != new.accountId { out.append("accountId") }
    if old.cardId != new.cardId { out.append("cardId") }
    if old.categoryId != new.categoryId { out.append("categoryId") }
    if old.tagId != new.tagId { out.append("tagId") }
    if old.transactedAt != new.transactedAt { out.append("transactedAt") }
    if old.value != new.value { out.append("value") }
    if old.ignore != new.ignore { out.append("ignore") }
    if old.percentage != new.percentage { out.append("percentage") }
    if old.description != new.description { out.append("description") }
    if old.transferGroupId != new.transferGroupId { out.append("transferGroupId") }
    if old.creditId != new.creditId { out.append("creditId") }
    if old.paidByTransactionId != new.paidByTransactionId { out.append("paidByTransactionId") }
    return out
  }

  /// Soft delete of one transaction. `base` is the updatedAt last seen, so a change made elsewhere is not lost.
  public static func deleteTransaction(id: String, base: Date?) -> LedgerAction {
    LedgerAction(
      label: "delete transaction",
      items: [LedgerItem(entity: .transaction, op: .delete, id: id, base: base)])
  }

  /// The rows of [start, end) the month screens show, from the device copy.
  /// Paid installments are left out, as the server query does.
  public static func monthRows(_ ledger: LocalLedger, start: Date, end: Date) -> [Transaction] {
    ledger.liveTransactions.filter {
      $0.transactedAt >= start && $0.transactedAt < end && $0.paidByTransactionId == nil
    }
  }
}
