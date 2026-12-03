import Foundation
import Testing
import WalletCore

@testable import WalletData

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func existing() -> Transaction {
  Transaction(
    id: "t", userId: "u", accountId: "acc", description: "Cafe", transactedAt: when, value: -10,
    createdAt: when, updatedAt: when)
}

@Suite struct FieldEditTests {
  @Test func onlyTheChangedColumnsAreSent() {
    let old = existing()
    let draft = WalletRepository.TransactionDraft(
      accountId: "acc", description: "Cafe", transactedAt: when, value: -15)
    let built = LedgerBuilders.saveTransaction(
      id: "t", userId: "u", draft: draft, base: when, now: when, previous: old)
    #expect(built.action.items[0].fields == ["value"])
  }

  @Test func aNewRowSendsTheWholeRow() {
    let draft = WalletRepository.TransactionDraft(accountId: "acc", transactedAt: when, value: -1)
    let built = LedgerBuilders.saveTransaction(id: "n", userId: "u", draft: draft, base: nil, now: when)
    #expect(built.action.items[0].fields == nil)
  }

  @Test func fieldsReachTheServerPayload() throws {
    let old = existing()
    var changed = old
    changed.description = "Latte"
    let fields = LedgerBuilders.changedFields(from: old, to: changed)
    let item = LedgerItem(
      entity: .transaction, op: .upsert, id: "t", base: when, row: LedgerItem.transactionRow(changed), fields: fields)
    let data = try JSONEncoder().encode([item])
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    #expect(json[0]["fields"] as? [String] == ["description"])
  }

  @Test func keepMineSendsRestore() {
    var ledger = LocalLedger(userId: "u")
    let t = existing()
    let action = LedgerAction(
      label: "edit", items: [LedgerItem(entity: .transaction, op: .upsert, id: "t", base: when)])
    ledger.enqueue(action, transactions: [t])
    ledger.markConflict(action.id, ids: ["t"])
    ledger.keepMine(action.id)
    #expect(ledger.outbox[0].items[0].restore == true)
    #expect(ledger.outbox[0].items[0].base == nil)
  }
}
