import Foundation
import Testing
import WalletCore

@testable import WalletData

private func tempStore() -> LedgerStore {
  LedgerStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)", isDirectory: true))
}

@Suite struct DeviceLedgerStartTests {
  @Test func aCopyDownloadedInAnEarlierRunIsInFrontOfTheScreensRightAtStart() async throws {
    let repo = WalletRepository(demo: DemoStore())
    let uid = try #require(repo.userId)
    let store = tempStore()
    var saved = LocalLedger(userId: uid)
    saved.merge(serverTransactions: [], serverCredits: [])  // marks it as downloaded
    try await store.save(saved)

    let device = DeviceLedger(repo: repo, store: store)
    await device.start()

    // No sync was needed: the screens already read the device copy.
    #expect(await repo.ledgerQueue.current() != nil)
  }

  @Test func aCopyThatWasNeverDownloadedStaysOutUntilTheFirstDownload() async throws {
    let repo = WalletRepository(demo: DemoStore())
    let device = DeviceLedger(repo: repo, store: tempStore())
    await device.start()
    #expect(await repo.ledgerQueue.current() == nil)
  }

  @Test func signingOutDetachesTheCopy() async throws {
    let repo = WalletRepository(demo: DemoStore())
    let uid = try #require(repo.userId)
    let store = tempStore()
    var saved = LocalLedger(userId: uid)
    saved.merge(serverTransactions: [], serverCredits: [])
    try await store.save(saved)
    let device = DeviceLedger(repo: repo, store: store)
    await device.start()
    #expect(await repo.ledgerQueue.current() != nil)

    await device.stop()
    #expect(await repo.ledgerQueue.current() == nil)
  }
}
