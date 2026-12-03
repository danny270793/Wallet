import Foundation
import Testing
import WalletCore

@testable import WalletData

private let now = Date(timeIntervalSince1970: 1_800_000_500)
private let seen = Date(timeIntervalSince1970: 1_800_000_000)

private func row(_ id: String, value: Double, account: String? = "acc", card: String? = nil, group: String? = nil, credit: String? = nil) -> Transaction {
  Transaction(
    id: id, userId: "u", accountId: account, cardId: card, description: id, transactedAt: now, value: value,
    transferGroupId: group, creditId: credit, createdAt: now, updatedAt: seen)
}

@Suite struct LedgerBuildersOpsTests {
  @Test func transferIsOneActionWithBothLegsInOrder() {
    let out = row("out", value: -100, group: "g")
    let into = row("in", value: 100, account: nil, card: "card", group: "g")
    let built = LedgerBuilders.transfer(outflow: out, inflow: into)
    #expect(built.action.items.map(\.id) == ["out", "in"])
    #expect(built.action.items.allSatisfy { $0.op == .upsert && $0.base == nil })
    #expect(built.rows.map(\.transferGroupId) == ["g", "g"])
  }

  @Test func updateTransferSendsTheBaseOfEachLeg() {
    let s = row("s", value: -10, group: "g")
    let t = row("t", value: 10, group: "g")
    let built = LedgerBuilders.updateTransfer(source: s, sourceBase: seen, target: t, targetBase: seen)
    #expect(built.action.items.map(\.base) == [seen, seen])
  }

  @Test func deferredPurchaseSendsTheCreditBeforeItsInstallments() {
    let credit = WalletCredit(
      id: "c", userId: "u", transactedAt: now, graceMonths: 0, termMonths: 2, createdAt: now, updatedAt: now)
    let installments = [row("i1", value: -50, credit: "c"), row("i2", value: -50, credit: "c")]
    let built = LedgerBuilders.deferredPurchase(credit: credit, installments: installments)
    #expect(built.action.items.map(\.entity) == [.credit, .transaction, .transaction])
    #expect(built.action.items.map(\.id) == ["c", "i1", "i2"])
    #expect(built.rows.count == 2)
  }

  @Test func deleteGroupSendsEveryRowWithItsBase() {
    let action = LedgerBuilders.deleteGroup(
      ids: ["i1", "i2"], creditId: nil, bases: ["i1": seen, "i2": seen])
    #expect(action.items.map(\.op) == [.delete, .delete])
    #expect(action.items.map(\.base) == [seen, seen])
  }
}
