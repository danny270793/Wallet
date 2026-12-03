import Foundation
import WalletCore

/// Reads from the device ledger with the same filters the server queries use, so a
/// screen shows the same rows online and offline. Pure functions.
public enum LedgerReads {
  private static func newestFirst(_ rows: [Transaction]) -> [Transaction] {
    rows.sorted { $0.transactedAt > $1.transactedAt }
  }

  /// Everything dated before the end of [year], for cumulative charts.
  public static func throughYear(_ ledger: LocalLedger, year: Int) -> [Transaction] {
    let end = WalletCalendar.date(year + 1, 1)
    return newestFirst(ledger.liveTransactions.filter { $0.paidByTransactionId == nil && $0.transactedAt < end })
  }

  /// Rows dated within [year] only.
  public static func inYear(_ ledger: LocalLedger, year: Int) -> [Transaction] {
    let start = WalletCalendar.date(year, 1)
    let end = WalletCalendar.date(year + 1, 1)
    return newestFirst(
      ledger.liveTransactions.filter { $0.paidByTransactionId == nil && $0.transactedAt >= start && $0.transactedAt < end })
  }

  /// Deferred installments. Early-paid ones come back only with [includePaid].
  public static func creditInstallments(_ ledger: LocalLedger, includePaid: Bool) -> [Transaction] {
    newestFirst(
      ledger.liveTransactions.filter { $0.creditId != nil && (includePaid || $0.paidByTransactionId == nil) })
  }

  /// Every installment of one credit, paid early or not, oldest first.
  public static func installments(_ ledger: LocalLedger, credit: String) -> [Transaction] {
    ledger.liveTransactions.filter { $0.creditId == credit }.sorted { $0.transactedAt < $1.transactedAt }
  }

  /// Case- and accent-insensitive search of the description, newest first.
  public static func search(_ ledger: LocalLedger, query: String, limit: Int) -> [Transaction] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return [] }
    let hits = ledger.liveTransactions.filter {
      $0.paidByTransactionId == nil
        && ($0.description?.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
    }
    return Array(newestFirst(hits).prefix(limit))
  }

  /// The accounts with their balance recomputed from the device rows.
  public static func accounts(_ accounts: [Account], _ ledger: LocalLedger) -> [Account] {
    accounts.map {
      var a = $0
      a.balance = ledger.accountBalance($0.id)
      return a
    }
  }

  /// The cards with their balance recomputed from the device rows.
  public static func cards(_ cards: [Card], _ ledger: LocalLedger) -> [Card] {
    cards.map {
      var c = $0
      c.balance = ledger.cardBalance($0.id)
      return c
    }
  }
}
