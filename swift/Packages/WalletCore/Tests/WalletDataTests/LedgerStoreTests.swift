import Foundation
import Testing
import WalletCore

@testable import WalletData

private func tempRoot() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("ledger-store-\(UUID().uuidString)", isDirectory: true)
}

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func ledgerWithOneUnsentRow(_ userId: String) -> LocalLedger {
  var ledger = LocalLedger(userId: userId)
  let t = Transaction(
    id: "x", userId: userId, accountId: "acc", description: "Coffee", transactedAt: when, value: -4,
    createdAt: when, updatedAt: when)
  let item = LedgerItem(entity: .transaction, op: .upsert, id: "x", row: LedgerItem.transactionRow(t))
  ledger.enqueue(LedgerAction(label: "add", items: [item]), transactions: [t])
  return ledger
}

@Suite struct LedgerStoreTests {
  @Test func missingFileGivesAnEmptyLedgerForThatUser() async {
    let store = LedgerStore(root: tempRoot())
    let ledger = await store.load(userId: "u1")
    #expect(ledger.userId == "u1")
    #expect(ledger.outbox.isEmpty)
    #expect(ledger.liveTransactions.isEmpty)
  }

  @Test func unsentChangesSurviveARestart() async throws {
    let root = tempRoot()
    try await LedgerStore(root: root).save(ledgerWithOneUnsentRow("u1"))

    // A new store instance reads the same folder, as after an app restart.
    let back = await LedgerStore(root: root).load(userId: "u1")
    #expect(back.outbox.count == 1)
    #expect(back.outbox[0].items.first?.id == "x")
    #expect(back.accountBalance("acc") == -4)
  }

  @Test func usersAreKeptApart() async throws {
    let store = LedgerStore(root: tempRoot())
    try await store.save(ledgerWithOneUnsentRow("u1"))
    let other = await store.load(userId: "u2")
    #expect(other.outbox.isEmpty)
    #expect(other.liveTransactions.isEmpty)
  }

  @Test func signOutErasesOnlyThatUser() async throws {
    let store = LedgerStore(root: tempRoot())
    try await store.save(ledgerWithOneUnsentRow("u1"))
    try await store.save(ledgerWithOneUnsentRow("u2"))
    try await store.erase(userId: "u1")
    #expect(await store.load(userId: "u1").outbox.isEmpty)
    #expect(await store.load(userId: "u2").outbox.count == 1)
  }

  @Test func unreadableFileIsMovedAsideNotDeleted() async throws {
    let root = tempRoot()
    let store = LedgerStore(root: root)
    let folder = root.appendingPathComponent("u1", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let broken = folder.appendingPathComponent("ledger.json")
    try Data("not json".utf8).write(to: broken)

    let ledger = await store.load(userId: "u1")
    #expect(ledger.outbox.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: broken.path))
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ledger.unreadable.json").path))
  }
}
