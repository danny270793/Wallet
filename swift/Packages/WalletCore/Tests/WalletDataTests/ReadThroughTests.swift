import Foundation
import Testing

@testable import WalletData

private struct Item: Codable, Sendable, Equatable {
  var id: String
  var name: String
}

private func tempCache() -> OfflineCache {
  OfflineCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString)", isDirectory: true))
}

/// Counts the calls the "server" got.
private actor Calls {
  private(set) var count = 0
  func hit() { count += 1 }
}

/// How many times the screens were told to reload.
private actor Reloads {
  private(set) var count = 0
  func bump() { count += 1 }
}

private func waitUntil(_ timeout: Double = 3, _ condition: @Sendable () async -> Bool) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return await condition()
}

private let a = Item(id: "1", name: "Cash")
private let a2 = Item(id: "1", name: "Cash (renamed)")

@Suite struct ReadThroughTests {
  @Test func savedDataComesBackAtOnceEvenIfTheServerIsVerySlow() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let start = Date()
    let served = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) {
      try await Task.sleep(for: .seconds(30))  // a connection that never answers
      return [a2]
    }
    #expect(served.value == [a])
    #expect(Date().timeIntervalSince(start) < 1.0)
    #expect(!served.fromCache)
  }

  @Test func theFirstTimeWithNothingSavedWaitsForTheServerAndSaves() async throws {
    let cache = tempCache()
    let served = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { [a] }
    #expect(served.value == [a])
    #expect(await cache.loadList(Item.self, user: "u", key: "k") == [a])
  }

  @Test func aBackgroundRefreshUpdatesTheSavedListAndTellsTheScreens() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let reloads = Reloads()
    await cache.setOnChange { Task { await reloads.bump() } }

    let served = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { [a2] }
    #expect(served.value == [a])  // the saved copy now

    #expect(await waitUntil { await reloads.count == 1 })
    #expect(await cache.loadList(Item.self, user: "u", key: "k") == [a2])
  }

  @Test func aRefreshThatChangedNothingDoesNotReloadTheScreens() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let reloads = Reloads()
    let calls = Calls()
    await cache.setOnChange { Task { await reloads.bump() } }

    _ = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) {
      await calls.hit()
      return [a]
    }
    #expect(await waitUntil { await calls.count == 1 })
    try await Task.sleep(for: .milliseconds(150))
    #expect(await reloads.count == 0)
  }

  @Test func theServerIsNotAskedAgainRightAway() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let calls = Calls()
    for _ in 0..<5 {
      _ = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) {
        await calls.hit()
        return [a]
      }
    }
    #expect(await waitUntil { await calls.count >= 1 })
    try await Task.sleep(for: .milliseconds(150))
    #expect(await calls.count == 1)
  }

  @Test func afterAWriteTheNextReadWaitsForTheServerOnce() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    // The list is loaded once in this session...
    _ = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { [a] }
    #expect(await waitUntil { await cache.loadList(Item.self, user: "u", key: "k") == [a] })
    try await Task.sleep(for: .milliseconds(100))

    // ...then something is written, so what is saved may be old.
    await cache.markStale()
    let served = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { [a2] }
    #expect(served.value == [a2])

    // And after that it is served from the device again.
    let again = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { [a] }
    #expect(again.value == [a2])
  }

  @Test func offlineServesTheSavedListAndNeverCallsTheServer() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let calls = Calls()
    let served = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { false }) {
      await calls.hit()
      return [a2]
    }
    #expect(served.value == [a])
    #expect(served.fromCache)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await calls.count == 0)
  }

  @Test func offlineWithNothingSavedSaysThereIsNoConnection() async throws {
    let cache = tempCache()
    await #expect(throws: NoConnectivityError.self) {
      _ = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { false }) { () async throws -> [Item] in
        throw URLError(.notConnectedToInternet)
      }
    }
  }

  @Test func aFailingRefreshKeepsTheSavedListUntouched() async throws {
    let cache = tempCache()
    await cache.saveList([a], user: "u", key: "k")
    let calls = Calls()
    _ = try await readThrough(user: "u", key: "k", cache: cache, isOnline: { true }) { () async throws -> [Item] in
      await calls.hit()
      throw URLError(.timedOut)
    }
    #expect(await waitUntil { await calls.count == 1 })
    try await Task.sleep(for: .milliseconds(100))
    #expect(await cache.loadList(Item.self, user: "u", key: "k") == [a])
  }
}
