import Foundation
import Testing

@testable import WalletCore

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func tx(
  _ id: String, _ value: Double, account: String? = "acc", card: String? = nil, credit: String? = nil,
  ignore: Bool = false
) -> Transaction {
  Transaction(
    id: id, userId: "u", accountId: account, cardId: card, description: id,
    transactedAt: when, value: value, ignore: ignore, creditId: credit, createdAt: when, updatedAt: when)
}

private func upsert(_ t: Transaction, base: Date? = nil) -> LedgerItem {
  LedgerItem(entity: .transaction, op: .upsert, id: t.id, base: base, row: LedgerItem.transactionRow(t))
}

private func delete(_ id: String) -> LedgerItem {
  LedgerItem(entity: .transaction, op: .delete, id: id, base: nil, row: nil)
}

@Suite struct LocalLedgerBalanceTests {
  @Test func accountBalanceCountsIgnoredRowsAndSkipsDeleted() {
    var ledger = LocalLedger(userId: "u")
    let rows = [tx("a", 100), tx("b", -30, ignore: true), tx("c", 999, account: "other")]
    ledger.enqueue(LedgerAction(label: "seed", items: rows.map { upsert($0) }), transactions: rows)
    #expect(ledger.accountBalance("acc") == 70)

    ledger.enqueue(LedgerAction(label: "del", items: [delete("a")]))
    #expect(ledger.accountBalance("acc") == -30)
  }

  @Test func cardBalanceLeavesOutCreditInstallments() {
    var ledger = LocalLedger(userId: "u")
    let rows = [
      tx("card-buy", -50, account: nil, card: "card"),
      tx("installment", -200, account: nil, card: "card", credit: "cred-1"),
    ]
    ledger.enqueue(LedgerAction(label: "buy", items: rows.map { upsert($0) }), transactions: rows)
    #expect(ledger.cardBalance("card") == -50)
  }
}

@Suite struct LocalLedgerOutboxTests {
  @Test func transferIsOneActionWithBothRows() {
    var ledger = LocalLedger(userId: "u")
    let out = tx("out", -100, account: "src")
    let into = tx("in", 100, account: "dst")
    ledger.enqueue(LedgerAction(label: "transfer", items: [upsert(out), upsert(into)]), transactions: [out, into])
    #expect(ledger.outbox.count == 1)
    #expect(ledger.outbox[0].items.count == 2)
    #expect(ledger.pendingCount == 1)
    #expect(ledger.accountBalance("src") == -100)
    #expect(ledger.accountBalance("dst") == 100)
  }

  @Test func appliedActionLeavesTheOutbox() {
    var ledger = LocalLedger(userId: "u")
    let action = LedgerAction(label: "add", items: [upsert(tx("x", 5))])
    ledger.enqueue(action, transactions: [tx("x", 5)])
    ledger.markApplied(action.id)
    #expect(ledger.outbox.isEmpty)
    #expect(ledger.accountBalance("acc") == 5)
  }

  @Test func conflictStaysInTheOutboxUntilTheUserDecides() {
    var ledger = LocalLedger(userId: "u")
    let action = LedgerAction(label: "edit", items: [upsert(tx("x", 5), base: when)])
    ledger.enqueue(action, transactions: [tx("x", 5)])
    ledger.markConflict(action.id, ids: ["x"])
    #expect(ledger.conflictCount == 1)
    #expect(ledger.readyActions.isEmpty)
    #expect(ledger.outbox[0].conflictIds == ["x"])

    ledger.keepMine(action.id)
    #expect(ledger.readyActions.count == 1)
    #expect(ledger.outbox[0].items[0].base == nil)
  }

  @Test func discardDropsMyChangeAndKeepsTheServerRow() {
    var ledger = LocalLedger(userId: "u")
    let action = LedgerAction(label: "edit", items: [upsert(tx("x", 5), base: when)])
    ledger.enqueue(action, transactions: [tx("x", 5)])
    ledger.markConflict(action.id, ids: ["x"])
    ledger.discard(action.id)
    #expect(ledger.outbox.isEmpty)
  }

  @Test func pulledRowsDoNotOverwriteUnsentChanges() {
    var ledger = LocalLedger(userId: "u")
    let mine = tx("x", 5)
    ledger.enqueue(LedgerAction(label: "edit", items: [upsert(mine)]), transactions: [mine])
    ledger.merge(serverTransactions: [tx("x", 1), tx("y", 2)], serverCredits: [])
    #expect(ledger.transactions["x"]?.value == 5)
    #expect(ledger.transactions["y"]?.value == 2)
  }
}

@Suite struct LocalLedgerPullTests {
  @Test func aNewLedgerHasNeverPulled() {
    #expect(LocalLedger(userId: "u").lastPulledAt == nil)
  }

  @Test func aPullRecordsWhenItHappenedAndSurvivesRestart() throws {
    var ledger = LocalLedger(userId: "u")
    ledger.merge(serverTransactions: [], serverCredits: [], now: when)
    #expect(ledger.lastPulledAt == when)
    let back = try JSONDecoder().decode(LocalLedger.self, from: JSONEncoder().encode(ledger))
    #expect(back.lastPulledAt == when)
  }

  @Test func aFileSavedBeforeThisFieldExistedStillLoads() throws {
    let old = #"{"userId":"u","transactions":{},"credits":{},"outbox":[],"deleted":[]}"#
    let ledger = try JSONDecoder().decode(LocalLedger.self, from: Data(old.utf8))
    #expect(ledger.lastPulledAt == nil)
  }
}

@Suite struct LedgerActionPayloadTests {
  @Test func transactionRowUsesTheRpcColumnNames() {
    let row = LedgerItem.transactionRow(tx("x", -10, account: nil, card: "card"))
    #expect(row["cardId"] == .string("card"))
    #expect(row["accountId"] == .null)
    #expect(row["value"] == .number(-10))
    #expect(row["deletedAt"] == .null)
  }

  @Test func actionEncodesToTheJsonTheRpcReads() throws {
    let action = LedgerAction(label: "add", items: [upsert(tx("x", 5), base: when)])
    let data = try JSONEncoder().encode(action.items)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    #expect(json[0]["entity"] as? String == "transaction")
    #expect(json[0]["op"] as? String == "upsert")
    #expect(json[0]["base"] != nil)
    let row = try #require(json[0]["row"] as? [String: Any])
    #expect(row["value"] as? Double == 5)
  }

  @Test func actionRoundTripsThroughTheOutboxFile() throws {
    var ledger = LocalLedger(userId: "u")
    ledger.enqueue(LedgerAction(label: "add", items: [upsert(tx("x", 5))]), transactions: [tx("x", 5)])
    let back = try JSONDecoder().decode(LocalLedger.self, from: JSONEncoder().encode(ledger))
    #expect(back == ledger)
  }
}

@Suite struct LocalLedgerConflictCopyTests {
  @Test func useServerReplacesMyRowWithTheServersCopy() {
    var ledger = LocalLedger(userId: "u")
    let mine = tx("x", 5)
    let action = LedgerAction(label: "edit", items: [upsert(mine, base: when)])
    ledger.enqueue(action, transactions: [mine])
    ledger.markConflict(action.id, ids: ["x"], serverRows: [tx("x", -7)])
    #expect(ledger.serverCopy("x")?.value == -7)

    ledger.useServer(action.id)
    #expect(ledger.transactions["x"]?.value == -7)
    #expect(ledger.outbox.isEmpty)
    #expect(ledger.serverCopy("x") == nil)
  }

  @Test func aRowDeletedOnTheServerHasNoCopyAndDisappears() {
    var ledger = LocalLedger(userId: "u")
    let mine = tx("x", 5)
    let action = LedgerAction(label: "edit", items: [upsert(mine, base: when)])
    ledger.enqueue(action, transactions: [mine])
    ledger.markConflict(action.id, ids: ["x"], serverRows: [])
    #expect(ledger.serverCopy("x") == nil)

    ledger.useServer(action.id)
    #expect(ledger.transactions["x"] == nil)
  }

  @Test func aFileSavedBeforeServerCopiesExistedStillLoads() throws {
    let old = #"{"userId":"u","transactions":{},"credits":{},"outbox":[],"deleted":[]}"#
    let ledger = try JSONDecoder().decode(LocalLedger.self, from: Data(old.utf8))
    #expect(ledger.serverCopy("anything") == nil)
  }
}

@Suite struct LocalLedgerStampTests {
  @Test func appliedStampsBecomeTheRowsVersionAndRebaseWaitingChanges() {
    let stamp = Date(timeIntervalSince1970: 1_800_000_900)
    var ledger = LocalLedger(userId: "u")
    let create = LedgerAction(label: "create", items: [upsert(tx("x", 5))])
    let edit = LedgerAction(label: "edit", items: [upsert(tx("x", 9), base: when)])
    ledger.enqueue(create, transactions: [tx("x", 5)])
    ledger.enqueue(edit, transactions: [tx("x", 9)])

    ledger.markApplied(create.id, stamps: ["x": stamp])

    #expect(ledger.transactions["x"]?.updatedAt == stamp)
    #expect(ledger.outbox.count == 1)
    #expect(ledger.outbox[0].items[0].base == stamp)
  }

  @Test func aCreateWithoutABaseStaysWithoutOne() {
    let stamp = Date(timeIntervalSince1970: 1_800_000_900)
    var ledger = LocalLedger(userId: "u")
    let first = LedgerAction(label: "create", items: [upsert(tx("x", 5))])
    let second = LedgerAction(label: "create other", items: [upsert(tx("x", 6))])
    ledger.enqueue(first, transactions: [tx("x", 5)])
    ledger.enqueue(second, transactions: [tx("x", 6)])
    ledger.markApplied(first.id, stamps: ["x": stamp])
    #expect(ledger.outbox[0].items[0].base == nil)
  }

  @Test func appliedWithoutStampsKeepsWorkingAsBefore() {
    var ledger = LocalLedger(userId: "u")
    let a = LedgerAction(label: "add", items: [upsert(tx("x", 5))])
    ledger.enqueue(a, transactions: [tx("x", 5)])
    ledger.markApplied(a.id)
    #expect(ledger.outbox.isEmpty)
  }
}

