import Foundation
import WalletCore

/// The device copy for one signed-in user, used by the iPhone, the watch and the TV alike.
/// It starts once, sends what is waiting, and puts the copy in front of the repository the
/// first time a download has filled it (until then the screens keep reading the server).
public actor DeviceLedger {
  private let repo: WalletRepository
  private let store: LedgerStore
  private var sync: LedgerSync?
  private var userId: String?
  private var attached = false

  public init(repo: WalletRepository, store: LedgerStore = .shared) {
    self.repo = repo
    self.store = store
  }

  /// Opens the copy for the signed-in user. Calling it again does nothing.
  ///
  /// If the copy was downloaded in an earlier run it goes in front of the screens right here, with no network
  /// involved, so they show their data at once even on a slow or missing connection. Only the very first run
  /// (nothing downloaded yet) waits for `syncNow`.
  public func start() async {
    guard sync == nil, let uid = repo.userId else { return }
    let s = LedgerSync(userId: uid, store: store, remote: repo)
    await s.open()
    sync = s
    userId = uid
    if !attached, await s.current.lastPulledAt != nil {
      await repo.ledgerQueue.attach(s)
      attached = true
    }
  }

  /// Sends what is waiting and brings the server's changes in.
  @discardableResult
  public func syncNow() async -> SyncResult? {
    await start()
    guard let sync else { return nil }
    let result = await sync.sync()
    if !attached, await sync.current.lastPulledAt != nil {
      await repo.ledgerQueue.attach(sync)
      attached = true
    }
    return result
  }

  /// What the device holds right now, or nil before `start`.
  public func snapshot() async -> LocalLedger? { await sync?.current }

  /// "Keep mine" on a conflicted change.
  public func keepMine(_ id: UUID) async { try? await sync?.keepMine(id) }

  /// "Use the other version" on a conflicted change.
  public func useServer(_ id: UUID) async { try? await sync?.useServer(id) }

  /// Sign-out: detaches the copy and erases this user's files, unsent changes included.
  public func stop() async {
    await repo.ledgerQueue.attach(nil)
    if let userId { try? await store.erase(userId: userId) }
    sync = nil
    userId = nil
    attached = false
  }
}
