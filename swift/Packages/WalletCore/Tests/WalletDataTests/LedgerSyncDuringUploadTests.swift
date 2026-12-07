import Foundation
import Testing
import WalletCore

@testable import WalletData

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func store() -> LedgerStore {
  LedgerStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("sd-\(UUID().uuidString)", isDirectory: true))
}

private func action(_ id: String) -> (LedgerAction, Transaction) {
  let t = Transaction(
    id: id, userId: "u", accountId: "acc", description: id, transactedAt: when, value: -1, createdAt: when, updatedAt: when)
  return (
    LedgerAction(
      label: id, items: [LedgerItem(entity: .transaction, op: .upsert, id: id, row: LedgerItem.transactionRow(t))]), t
  )
}

/// A server that, while it applies the first action, receives a second change and a second sync request:
/// what happens when the user saves again during an upload on a slow connection.
private actor BusyServer: LedgerRemote {
  var sync: LedgerSync?
  private(set) var sent: [UUID] = []
  var second: (LedgerAction, Transaction)?

  func attach(_ sync: LedgerSync, second: (LedgerAction, Transaction)) {
    self.sync = sync
    self.second = second
  }

  func pullLedger() async throws -> (transactions: [Transaction], credits: [WalletCredit]) { ([], []) }

  func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    sent.append(action.id)
    if sent.count == 1, let sync, let second {
      try await sync.enqueue(second.0, transactions: [second.1])
      _ = await sync.sync()  // this one must not be lost
    }
    return .applied(stamps: [:])
  }
}

@Suite struct LedgerSyncDuringUploadTests {
  @Test func aChangeMadeDuringAnUploadIsSentByTheSameRun() async throws {
    let server = BusyServer()
    let sync = LedgerSync(userId: "u", store: store(), remote: server)
    await sync.open()
    let first = action("first")
    let second = action("second")
    await server.attach(sync, second: second)
    try await sync.enqueue(first.0, transactions: [first.1])

    #expect(await sync.sync() == .synced)

    #expect(await server.sent == [first.0.id, second.0.id])
    #expect(await sync.current.outbox.isEmpty)
  }
}
