import SwiftUI
import WalletCore
import WalletData

/// App-wide state: the repository, the session and a change counter.
///
/// Demo mode swaps [repo] for an in-memory repository full of fake data (see
/// `WalletRepository(demo:)`); the real repository and its Supabase client sit
/// untouched until the user signs out of the demo.
///
/// Every successful write bumps [dataVersion]; screens reload in
/// `.task(id: model.dataVersion)`, so lists, totals and charts on other tabs
/// stay in sync without each screen knowing about the others.
@MainActor @Observable
final class AppModel {
  /// What every screen reads and writes: the demo repository while in demo mode.
  private(set) var repo: WalletRepository?
  /// The Supabase-backed repository (nil without `WalletConfig.plist`).
  private let liveRepo: WalletRepository?
  private(set) var isSignedIn = false
  private(set) var isDemo = false
  private(set) var dataVersion = 0
  /// Message of the last failed write, shown as an alert.
  var actionError: String?
  /// Changes saved on this device and not sent yet.
  private(set) var ledgerPending = 0
  /// Changes the server refused because the same record changed elsewhere; the user decides.
  private(set) var ledgerConflicts: [LedgerAction] = []
  private(set) var isOnline = true
  private var ledgerSync: LedgerSync?
  /// True once the device copy stands in front of the repository. That waits for the first
  /// download: before it the copy is empty, so the lists keep reading the server.
  private var ledgerAttached = false
  private var networkTask: Task<Void, Never>?

  /// Changes that would be lost if the user signed out now.
  var unsentCount: Int { ledgerPending + ledgerConflicts.count }

  init() {
    let live = WalletConfig.fromBundle().map { WalletRepository(config: $0) }
    liveRepo = live
    repo = live
    isSignedIn = live?.hasSession ?? false
    if let repo = live {
      // The watch app has no login screen: it signs in with this session.
      let bridge = SessionBridge.shared
      bridge.currentTokens = { await repo.freshSessionTokens() }
      bridge.activate()
      Task { await self.observeAuth(repo) }
    }
    #if DEBUG
      // `-startDemo YES` opens straight into demo mode (handy for simulator screenshots).
      if UserDefaults.standard.bool(forKey: "startDemo") { startDemo() }
    #endif
    if isSignedIn { attachLedger() }
  }

  /// Puts the device ledger in front of the repository for the signed-in user: writes are
  /// saved on the device first and sent by `LedgerSync`, and every list reads the device copy,
  /// so the app works the same online and offline. Sends again whenever the network returns.
  func attachLedger() {
    guard let repo = liveRepo, let uid = repo.userId, ledgerSync == nil else { return }
    Task {
      let sync = LedgerSync(userId: uid, store: .shared, remote: repo)
      await sync.open()
      ledgerSync = sync
      await refreshLedgerStatus()
      await syncNow()
    }
    networkTask?.cancel()
    networkTask = Task {
      for await online in NetworkMonitor().updates {
        isOnline = online
        if online { await syncNow() }
      }
    }
  }

  /// Sends what is waiting and brings the server's changes in.
  func syncNow() async {
    guard let sync = ledgerSync else { return }
    _ = await sync.sync()
    // Put the device copy in front of the screens only after a download has filled it.
    if !ledgerAttached, await sync.current.lastPulledAt != nil, let repo = liveRepo {
      await repo.ledgerQueue.attach(sync)
      ledgerAttached = true
    }
    await refreshLedgerStatus()
    dataVersion += 1
  }

  /// Counts what is pending and what needs a decision, from the device ledger.
  func refreshLedgerStatus() async {
    guard let sync = ledgerSync else {
      ledgerPending = 0
      ledgerConflicts = []
      return
    }
    let ledger = await sync.current
    ledgerPending = ledger.pendingCount
    ledgerConflicts = ledger.outbox.filter { $0.status == .conflict }
  }

  /// The device ledger, for the sync screen.
  func currentLedger() async -> LocalLedger? { await ledgerSync?.current }

  /// "Keep mine": send the conflicted change again so it replaces the other version.
  func keepMine(_ id: UUID) async {
    try? await ledgerSync?.keepMine(id)
    await syncNow()
  }

  /// "Use the other version": drop my change and show what the server has.
  func useServer(_ id: UUID) async {
    try? await ledgerSync?.discard(id)
    await syncNow()
  }

  private func observeAuth(_ repo: WalletRepository) async {
    for await (_, session) in repo.client.auth.authStateChanges {
      // The demo is not tied to the Supabase session; leave it alone.
      guard !isDemo else { continue }
      isSignedIn = session != nil
      // Sign-in, token refresh and sign-out all reach the watch.
      SessionBridge.shared.send(session.map { SessionTokens(accessToken: $0.accessToken, refreshToken: $0.refreshToken) })
    }
  }

  func didSignIn() {
    isSignedIn = true
    attachLedger()
  }

  /// Enters demo mode: a new fake ledger dated around today, kept in memory.
  /// Nothing is sent to Supabase, saved to disk or reported to `wallet_actions`.
  func startDemo() {
    AppLog.isDemo = true
    repo = WalletRepository(demo: DemoStore())
    isDemo = true
    isSignedIn = true
    dataVersion += 1
  }

  /// Leaves demo mode (dropping its data) or signs out of the real account.
  func signOut() async {
    if isDemo {
      AppLog.isDemo = false
      isDemo = false
      repo = liveRepo
      isSignedIn = liveRepo?.hasSession ?? false
      dataVersion += 1
      return
    }
    // Sign-out erases this user's device copy, including changes not yet sent. The
    // sign-out screen warns about them first (`unsentCount`).
    networkTask?.cancel()
    networkTask = nil
    ledgerSync = nil
    ledgerAttached = false
    ledgerPending = 0
    ledgerConflicts = []
    if let liveRepo {
      await liveRepo.ledgerQueue.attach(nil)
      if let uid = liveRepo.userId { try? await LedgerStore.shared.erase(userId: uid) }
    }
    try? await repo?.signOut()
    isSignedIn = false
  }

  /// Runs a write; on success bumps [dataVersion], on failure shows an alert.
  @discardableResult
  func perform(_ label: String, _ action: (WalletRepository) async throws -> Void) async -> Bool {
    guard let repo else { return false }
    do {
      try await action(repo)
      dataVersion += 1
      await refreshLedgerStatus()
      return true
    } catch {
      AppLog.error(label, error)
      actionError = L("unexpectedError")
      return false
    }
  }
}

/// A screen's loaded value, plus where it came from.
struct Loadable<T: Sendable> {
  var value: T?
  var failure: LoadFailure?
  var fromCache = false

  var isLoading: Bool { value == nil && failure == nil }

  /// Fetches and returns the next state; keeps the last value on refresh failures.
  func loaded(_ fetch: () async throws -> Served<T>) async -> Loadable<T> {
    var next = self
    do {
      let served = try await fetch()
      next.value = served.value
      next.fromCache = served.fromCache
      next.failure = nil
    } catch is CancellationError {
    } catch {
      AppLog.error("load failed", error)
      if next.value == nil { next.failure = LoadFailure(error) }
    }
    return next
  }
}
