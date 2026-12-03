import Foundation
import Testing
import WalletCore

@testable import WalletData

private let now = Date(timeIntervalSince1970: 1_800_000_500)
private let seen = Date(timeIntervalSince1970: 1_800_000_000)
private let day = Date(timeIntervalSince1970: 1_800_100_000)

private func draft(value: Double = -4, at: Date = day) -> WalletRepository.TransactionDraft {
  WalletRepository.TransactionDraft(accountId: "acc", description: "Coffee", transactedAt: at, value: value)
}

@Suite struct LedgerBuildersTests {
  @Test func newTransactionIsAnUpsertWithNoBase() {
    let (action, row) = LedgerBuilders.saveTransaction(
      id: "t1", userId: "u", draft: draft(), base: nil, now: now)
    #expect(action.items.count == 1)
    #expect(action.items[0].op == .upsert)
    #expect(action.items[0].base == nil)
    #expect(row.id == "t1")
    #expect(row.value == -4)
    #expect(row.createdAt == now)
    #expect(row.updatedAt == now)
  }

  @Test func updateKeepsTheBaseSoTheServerCanDetectChanges() {
    let (action, row) = LedgerBuilders.saveTransaction(
      id: "t1", userId: "u", draft: draft(value: -9), base: seen, now: now)
    #expect(action.items[0].base == seen)
    // The local row keeps the server's updatedAt until the server confirms the write.
    #expect(row.updatedAt == seen)
    #expect(row.value == -9)
  }

  @Test func deleteSendsTheBaseAndNoRow() {
    let action = LedgerBuilders.deleteTransaction(id: "t1", base: seen)
    #expect(action.items.count == 1)
    #expect(action.items[0].op == .delete)
    #expect(action.items[0].base == seen)
    #expect(action.items[0].row == nil)
  }

  @Test func monthRowsKeepsTheMonthAndDropsPaidAndDeletedRows() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = start.addingTimeInterval(30 * 86_400)
    var ledger = LocalLedger(userId: "u")
    let inMonth = Transaction(
      id: "in", userId: "u", accountId: "acc", transactedAt: start.addingTimeInterval(86_400), value: -1,
      createdAt: now, updatedAt: now)
    let before = Transaction(
      id: "before", userId: "u", accountId: "acc", transactedAt: start.addingTimeInterval(-86_400), value: -2,
      createdAt: now, updatedAt: now)
    var paid = inMonth
    paid.id = "paid"
    paid.paidByTransactionId = "pay"
    let gone = Transaction(
      id: "gone", userId: "u", accountId: "acc", transactedAt: start.addingTimeInterval(86_400), value: -3,
      createdAt: now, updatedAt: now)
    ledger.enqueue(LedgerAction(label: "seed", items: []), transactions: [inMonth, before, paid, gone])
    ledger.enqueue(LedgerBuilders.deleteTransaction(id: "gone", base: nil))

    let rows = LedgerBuilders.monthRows(ledger, start: start, end: end)
    #expect(rows.map(\.id) == ["in"])
  }
}
