import Foundation
import Testing
import WalletCore

@testable import WalletData

private let d2026 = WalletCalendar.date(2026, 6, 15)
private let d2025 = WalletCalendar.date(2025, 6, 15)
private let d2027 = WalletCalendar.date(2027, 2, 1)

private func row(
  _ id: String, _ at: Date, value: Double = -1, desc: String? = nil, account: String? = "acc", card: String? = nil,
  credit: String? = nil, paidBy: String? = nil
) -> Transaction {
  Transaction(
    id: id, userId: "u", accountId: account, cardId: card, description: desc, transactedAt: at, value: value,
    creditId: credit, paidByTransactionId: paidBy, createdAt: d2026, updatedAt: d2026)
}

private func ledger(_ rows: [Transaction]) -> LocalLedger {
  var l = LocalLedger(userId: "u")
  l.enqueue(LedgerAction(label: "seed", items: []), transactions: rows)
  return l
}

@Suite struct LedgerReadsTests {
  @Test func throughYearKeepsEarlierYearsAndDropsLaterOnes() {
    let l = ledger([row("a", d2025), row("b", d2026), row("c", d2027)])
    #expect(LedgerReads.throughYear(l, year: 2026).map(\.id) == ["b", "a"])
  }

  @Test func inYearKeepsOnlyThatYear() {
    let l = ledger([row("a", d2025), row("b", d2026), row("c", d2027)])
    #expect(LedgerReads.inYear(l, year: 2026).map(\.id) == ["b"])
  }

  @Test func paidInstallmentsAreLeftOutUnlessAsked() {
    let l = ledger([
      row("owed", d2026, credit: "c"), row("paid", d2026, credit: "c", paidBy: "pay"), row("plain", d2026),
    ])
    #expect(LedgerReads.creditInstallments(l, includePaid: false).map(\.id) == ["owed"])
    #expect(Set(LedgerReads.creditInstallments(l, includePaid: true).map(\.id)) == ["owed", "paid"])
  }

  @Test func installmentsOfOneCreditComeOldestFirstAndKeepPaidOnes() {
    let l = ledger([
      row("late", d2027, credit: "c"), row("early", d2025, credit: "c", paidBy: "pay"), row("other", d2026, credit: "x"),
    ])
    #expect(LedgerReads.installments(l, credit: "c").map(\.id) == ["early", "late"])
  }

  @Test func searchIgnoresCaseAndAccents() {
    let l = ledger([row("a", d2026, desc: "Café con leche"), row("b", d2026, desc: "Taxi")])
    #expect(LedgerReads.search(l, query: "CAFE", limit: 10).map(\.id) == ["a"])
    #expect(LedgerReads.search(l, query: "  ", limit: 10).isEmpty)
  }

  @Test func searchHonoursTheLimit() {
    let l = ledger((0..<5).map { row("r\($0)", d2026, desc: "coffee") })
    #expect(LedgerReads.search(l, query: "coffee", limit: 2).count == 2)
  }

  @Test func balancesComeFromTheDeviceRows() {
    let l = ledger([
      row("a", d2026, value: 100), row("b", d2026, value: -30, account: nil, card: "card"),
      row("c", d2026, value: -500, account: nil, card: "card", credit: "cr"),
    ])
    let account = Account(id: "acc", userId: "u", name: "A", createdAt: d2026, updatedAt: d2026, balance: 999)
    #expect(LedgerReads.accounts([account], l).first?.balance == 100)
  }
}
