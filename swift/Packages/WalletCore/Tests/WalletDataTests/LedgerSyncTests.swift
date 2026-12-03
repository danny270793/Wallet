import Foundation
import Testing
import WalletCore

@testable import WalletData

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func root() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("ledger-sync-\(UUID().uuidString)", isDirectory: true)
}

private func action(_ id: String, value: Double = -4) -> (LedgerAction, Transaction) {
  let t = Transaction(
    id: id, userId: "u", accountId: "acc", description: id, transactedAt: when, value: value,
    createdAt: when, updatedAt: when)
  let item = LedgerItem(entity: .transaction, op: .upsert, id: id, row: LedgerItem.transactionRow(t))
  return (LedgerAction(label: id, items: [item]), t)
}

/// A server that answers from a script, and records what it received.
private actor FakeRemote: LedgerRemote {
  var pullError: Error?
  var outcomes: [Result<ApplyOutcome, Error>] = []
  var serverRows: [Transaction] = []
  private(set) var sent: [UUID] = []
  /// The base of the first item of each action, as it was when sent.
  private(set) var sentBases: [Date?] = []

  func setServerRows(_ rows: [Transaction]) { serverRows = rows }

  func script(pull: Error? = nil, outcomes: [Result<ApplyOutcome, Error>]) {
    pullError = pull
    self.outcomes = outcomes
  }

  func pullLedger() async throws -> (transactions: [Transaction], credits: [WalletCredit]) {
    if let pullError { throw pullError }
    return (serverRows, [])
  }

  func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    sent.append(action.id)
    sentBases.append(action.items.first?.base)
    guard !outcomes.isEmpty else { return .applied(stamps: [:]) }
    return try outcomes.removeFirst().get()
  }
}

@Suite struct LedgerSyncTests {
  @Test func queuedActionsAreSentAndLeaveTheOutbox() async throws {
    let remote = FakeRemote()
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    let (a, t) = action("x")
    try await sync.enqueue(a, transactions: [t])

    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
    #expect(await remote.sent == [a.id])
  }

  @Test func offlineKeepsTheQueueOnTheDevice() async throws {
    let store = LedgerStore(root: root())
    let remote = FakeRemote()
    await remote.script(pull: URLError(.notConnectedToInternet), outcomes: [])
    let sync = LedgerSync(userId: "u", store: store, remote: remote)
    await sync.open()
    let (a, t) = action("x")
    try await sync.enqueue(a, transactions: [t])

    #expect(await sync.sync() == .offline)
    #expect(await sync.current.outbox.count == 1)
  }

  @Test func queueSurvivesARestartAndSendsLater() async throws {
    let store = LedgerStore(root: root())
    let remote = FakeRemote()
    await remote.script(pull: URLError(.notConnectedToInternet), outcomes: [])
    let first = LedgerSync(userId: "u", store: store, remote: remote)
    await first.open()
    let (a, t) = action("x")
    try await first.enqueue(a, transactions: [t])
    _ = await first.sync()

    // Restart: a new engine reads the same folder and sends once the network is back.
    await remote.script(pull: nil, outcomes: [])
    let second = LedgerSync(userId: "u", store: store, remote: remote)
    await second.open()
    #expect(await second.current.outbox.count == 1)
    #expect(await second.sync() == .synced)
    #expect(await second.current.outbox.isEmpty)
  }

  @Test func aConflictStopsTheQueueUntilTheUserDecides() async throws {
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.conflict(ids: ["x"]))])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    let (first, t1) = action("x")
    let (second, t2) = action("y")
    try await sync.enqueue(first, transactions: [t1])
    try await sync.enqueue(second, transactions: [t2])

    #expect(await sync.sync() == .needsAttention(conflicts: 1))
    // The later action must not go out before the conflicted one is resolved.
    #expect(await remote.sent == [first.id])
    #expect(await sync.current.readyActions.map(\.id) == [second.id])
  }

  @Test func keepMineSendsTheConflictedActionAgain() async throws {
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.conflict(ids: ["x"]))])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    let (a, t) = action("x")
    try await sync.enqueue(a, transactions: [t])
    _ = await sync.sync()

    try await sync.keepMine(a.id)
    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
  }

  @Test func aDuplicateCountsAsSent() async throws {
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.duplicate)])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    let (a, t) = action("x")
    try await sync.enqueue(a, transactions: [t])

    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
  }

  @Test func anotherErrorKeepsTheQueueForTheNextRun() async throws {
    struct ServerError: Error {}
    let remote = FakeRemote()
    await remote.script(outcomes: [.failure(ServerError())])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    let (a, t) = action("x")
    try await sync.enqueue(a, transactions: [t])

    if case .failed = await sync.sync() {} else { Issue.record("expected .failed") }
    #expect(await sync.current.outbox.count == 1)
  }
}

@Suite struct LedgerSyncConflictCopyTests {
  @Test func aConflictKeepsTheServersCopyToCompareWith() async throws {
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.conflict(ids: ["x"]))])
    let (a, mine) = action("x", value: -4)
    await remote.setServerRows([{ var t = mine; t.value = -99; return t }()])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    try await sync.enqueue(a, transactions: [mine])

    _ = await sync.sync()
    #expect(await sync.current.serverCopy("x")?.value == -99)
    #expect(await sync.current.transactions["x"]?.value == -4)
  }

  @Test func useTheOtherVersionShowsTheServersCopyAndDropsMine() async throws {
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.conflict(ids: ["x"]))])
    let (a, mine) = action("x", value: -4)
    await remote.setServerRows([{ var t = mine; t.value = -99; return t }()])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()
    try await sync.enqueue(a, transactions: [mine])
    _ = await sync.sync()

    try await sync.useServer(a.id)
    #expect(await sync.current.outbox.isEmpty)
    #expect(await sync.current.transactions["x"]?.value == -99)
  }
}

@Suite struct LedgerSyncStampTests {
  @Test func anEditQueuedAfterACreateUsesTheStampTheServerGave() async throws {
    let serverTime = Date(timeIntervalSince1970: 1_800_000_900)
    let remote = FakeRemote()
    await remote.script(outcomes: [.success(.applied(stamps: ["x": serverTime]))])
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: root()), remote: remote)
    await sync.open()

    // Create, then edit before the create has been sent: the edit's base is the device clock.
    let (create, row) = action("x", value: -10)
    try await sync.enqueue(create, transactions: [row])
    let edit = LedgerBuilders.saveTransaction(
      id: "x", userId: "u", draft: WalletRepository.TransactionDraft(
        accountId: "acc", description: "x", transactedAt: when, value: -15),
      base: row.updatedAt, now: when)
    try await sync.enqueue(edit.action, transactions: [edit.row])

    // The server applies the create and tells us its own stamp. The edit must now start from it.
    await remote.script(outcomes: [.success(.applied(stamps: ["x": serverTime])), .success(.applied(stamps: [:]))])
    #expect(await sync.sync() == .synced)
    #expect(await remote.sentBases == [nil, serverTime])
  }
}

