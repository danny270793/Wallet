import Foundation
import WalletCore

/// Operations that write several rows, each as ONE action: the server applies all
/// of its rows or none. Pure functions, no network.
extension LedgerBuilders {
  private static func upsert(_ row: Transaction, base: Date? = nil) -> LedgerItem {
    LedgerItem(entity: .transaction, op: .upsert, id: row.id, base: base, row: LedgerItem.transactionRow(row))
  }

  private static func delete(_ id: String, base: Date?) -> LedgerItem {
    LedgerItem(entity: .transaction, op: .delete, id: id, base: base)
  }

  /// Both legs of a transfer, written together. [rows] are what the screens show meanwhile.
  public static func transfer(outflow: Transaction, inflow: Transaction) -> (action: LedgerAction, rows: [Transaction]) {
    (LedgerAction(label: "transfer", items: [upsert(outflow), upsert(inflow)]), [outflow, inflow])
  }

  /// Rewrites both legs of an existing transfer. Each leg carries the updatedAt last seen.
  public static func updateTransfer(
    source: Transaction, sourceBase: Date?, target: Transaction, targetBase: Date?
  ) -> (action: LedgerAction, rows: [Transaction]) {
    (
      LedgerAction(
        label: "update transfer", items: [upsert(source, base: sourceBase), upsert(target, base: targetBase)]),
      [source, target]
    )
  }

  /// A deferred purchase: the credit header first (installments point to it), then one row per month.
  public static func deferredPurchase(
    credit: WalletCredit, installments: [Transaction]
  ) -> (action: LedgerAction, credit: WalletCredit, rows: [Transaction]) {
    let header = LedgerItem(
      entity: .credit, op: .upsert, id: credit.id, base: nil, row: LedgerItem.creditRow(credit))
    return (
      LedgerAction(label: "deferred purchase", items: [header] + installments.map { upsert($0) }), credit,
      installments
    )
  }

  /// Deletes [ids] and, when [creditId] is given, the credit header too (after its installments).
  /// [bases] holds the updatedAt last seen for the rows that have one.
  public static func deleteGroup(ids: [String], creditId: String?, bases: [String: Date]) -> LedgerAction {
    var items = ids.map { delete($0, base: bases[$0]) }
    if let creditId {
      items.append(LedgerItem(entity: .credit, op: .delete, id: creditId, base: bases[creditId]))
    }
    return LedgerAction(label: "delete", items: items)
  }
}
