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
  /// True while "Sync now" asks the server for everything again.
  private(set) var isSyncing = false
  /// When the last "Sync now" finished on this device.
  private(set) var lastSyncedAt: Date? = UserDefaults.standard.object(forKey: "wallet_last_sync") as? Date
  /// Changes saved on this device and not sent yet.
  private(set) var ledgerPending = 0
  /// Changes the server refused because the same record changed elsewhere; the user decides.
  private(set) var ledgerConflicts: [LedgerAction] = []
  private(set) var isOnline = true
  /// The device copy for the signed-in user (nil without a session or without a server config).
  private var deviceLedger: DeviceLedger?
  private var networkTask: Task<Void, Never>?

  /// Pull to refresh: lists on this device are asked from the server again before the screen reloads.
  func forceReload(_ load: () async -> Void) async {
    await repo?.markCachesStale()
    await load()
  }

  /// "Sync now" in Settings: asks the server for the core lists, so every screen reloads with fresh data.
  func syncNow() async {
    guard let repo, !isSyncing else { return }
    isSyncing = true
    defer { isSyncing = false }
    // Changes saved on this device go up first, then everything is asked from the server again.
    await deviceLedger?.syncNow()
    await refreshLedgerStatus()
    await repo.markCachesStale()
    _ = try? await repo.accounts()
    _ = try? await repo.cards()
    _ = try? await repo.categories()
    _ = try? await repo.tags()
    dataVersion += 1
    let now = Date()
    UserDefaults.standard.set(now, forKey: "wallet_last_sync")
    lastSyncedAt = now
  }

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
      // A background refresh brought something new, or a sync finished: reload what is on screen.
      Task {
        await repo.onDataRefreshed { [weak self] in
          Task { @MainActor in
            await self?.refreshLedgerStatus()
            self?.dataVersion += 1
          }
        }
      }
    }
    #if DEBUG
      // `-startDemo YES` opens straight into demo mode (handy for simulator screenshots).
      if UserDefaults.standard.bool(forKey: "startDemo") { startDemo() }
    #endif
    if isSignedIn { attachLedger() }
  }

  /// Opens the device copy for the signed-in user and keeps it in step with the network.
  func attachLedger() {
    guard let repo = liveRepo, repo.userId != nil, deviceLedger == nil else { return }
    let device = DeviceLedger(repo: repo)
    deviceLedger = device
    Task {
      // The copy from the last run goes in front of the screens right away, with no network involved.
      await device.start()
      await refreshLedgerStatus()
      dataVersion += 1
      // Then the server is asked in the background, and the screens reload when it answers. A slow or
      // missing connection never holds up what is already on screen.
      await device.syncNow()
      await refreshLedgerStatus()
      dataVersion += 1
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
  /// Counts what is pending and what needs a decision, from the device copy.
  func refreshLedgerStatus() async {
    guard let ledger = await deviceLedger?.snapshot() else {
      ledgerPending = 0
      ledgerConflicts = []
      return
    }
    ledgerPending = ledger.pendingCount
    ledgerConflicts = ledger.outbox.filter { $0.status == .conflict }
  }

  /// The device copy, for the sync screen.
  func currentLedger() async -> LocalLedger? { await deviceLedger?.snapshot() }

  /// "Keep mine": send the conflicted change again so it replaces the other version.
  func keepMine(_ id: UUID) async {
    await deviceLedger?.keepMine(id)
    await syncNow()
  }

  /// "Use the other version": keep the server's copy and drop my change.
  func useServer(_ id: UUID) async {
    await deviceLedger?.useServer(id)
    await refreshLedgerStatus()
    dataVersion += 1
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
    await deviceLedger?.stop()
    deviceLedger = nil
    ledgerPending = 0
    ledgerConflicts = []
    try? await repo?.signOut()
    isSignedIn = false
  }

  /// Runs a write; on success bumps [dataVersion], on failure shows an alert.
  @discardableResult
  func perform(_ label: String, _ action: (WalletRepository) async throws -> Void) async -> Bool {
    guard let repo else { return false }
    do {
      try await action(repo)
      // Lists loaded before this write are stale: the next read of each waits for the server once.
      await repo.markCachesStale()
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
