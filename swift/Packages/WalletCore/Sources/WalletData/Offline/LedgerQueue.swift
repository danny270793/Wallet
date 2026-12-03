import Foundation

/// Holds the device ledger for the repository. Empty until the app attaches one
/// after sign-in; while it is empty the repository keeps its direct path.
public actor LedgerQueue {
  private var sync: LedgerSync?

  public init() {}

  public func attach(_ sync: LedgerSync?) { self.sync = sync }

  public func current() -> LedgerSync? { sync }
}
