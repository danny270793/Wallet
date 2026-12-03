import Foundation
import WalletCore

/// Keeps each user's `LocalLedger` in a JSON file under Application Support:
/// `wallet_local/<userId>/ledger.json`. Writes are atomic, so a crash never
/// leaves half a file. A file that cannot be read is moved aside, not deleted,
/// and the user starts from the server again.
public actor LedgerStore {
  public static let shared = LedgerStore()

  private let root: URL

  public init(root: URL? = nil) {
    self.root =
      root
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("wallet_local", isDirectory: true)
  }

  private func folder(_ userId: String) throws -> URL {
    let safe = userId.replacingOccurrences(of: #"[^a-zA-Z0-9_\-]"#, with: "_", options: .regularExpression)
    let dir = root.appendingPathComponent(safe, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func file(_ userId: String) throws -> URL {
    try folder(userId).appendingPathComponent("ledger.json")
  }

  /// The saved ledger for [userId], or an empty one when there is none.
  public func load(userId: String) -> LocalLedger {
    guard let url = try? file(userId), FileManager.default.fileExists(atPath: url.path) else {
      return LocalLedger(userId: userId)
    }
    do {
      var ledger = try WalletJSON.decoder.decode(LocalLedger.self, from: Data(contentsOf: url))
      ledger.userId = userId
      return ledger
    } catch {
      AppLog.error("local ledger unreadable, moved aside", error)
      let aside = url.deletingLastPathComponent().appendingPathComponent("ledger.unreadable.json")
      try? FileManager.default.removeItem(at: aside)
      try? FileManager.default.moveItem(at: url, to: aside)
      return LocalLedger(userId: userId)
    }
  }

  /// Writes [ledger] for its user. Throws if the disk write fails, so the caller can tell the user.
  public func save(_ ledger: LocalLedger) throws {
    guard let userId = ledger.userId, !userId.isEmpty else { return }
    let data = try WalletJSON.encoder.encode(ledger)
    try data.write(to: try file(userId), options: .atomic)
  }

  /// Sign-out: erases everything kept for [userId], including unsent changes.
  public func erase(userId: String) throws {
    let dir = try folder(userId)
    if FileManager.default.fileExists(atPath: dir.path) {
      try FileManager.default.removeItem(at: dir)
    }
  }
}
