import Foundation
import Supabase
import WalletCore

/// Supabase side of the offline sync: reads every live row, and sends one
/// `LedgerAction` through `wallet_apply_action`.
extension WalletRepository: LedgerRemote {
  private struct ApplyResponse: Decodable {
    var status: String
    var conflicts: [String]?
    /// Row id to the updatedAt the server gave it (milliseconds, as the app keeps them).
    var updatedAt: [String: String]?
  }

  /// The JSON array the RPC reads as `p_items`. Dates go out at millisecond
  /// precision, which the server compares against.
  static func itemsPayload(_ items: [LedgerItem]) throws -> AnyJSON {
    // The version each row was last seen at must reach the server as the exact millisecond.
    let items = items.map { item -> LedgerItem in
      var item = item
      item.base = item.base.map(LedgerDates.version)
      return item
    }
    let data = try WalletJSON.encoder.encode(items)
    return try JSONDecoder().decode(AnyJSON.self, from: data)
  }

  public func pullLedger() async throws -> (transactions: [Transaction], credits: [WalletCredit]) {
    if demo != nil { return ([], []) }
    var transactions: [Transaction] = []
    var from = 0
    let page = 1000
    while true {
      let rows: [Transaction] = try await client.from("wallet_transactions").select(Self.txSelect)
        .is("deletedAt", value: nil)
        .order("id")
        .range(from: from, to: from + page - 1)
        .execute().value
      transactions += rows
      if rows.count < page { break }
      from += page
    }
    let credits: [WalletCredit] = try await client.from("wallet_credits").select(Self.creditSelect)
      .is("deletedAt", value: nil)
      .order("id")
      .execute().value
    return (transactions, credits)
  }

  public func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    if demo != nil { return .applied(stamps: [:]) }
    let response: ApplyResponse = try await client.rpc(
      "wallet_apply_action",
      params: [
        "p_action_id": AnyJSON.string(action.id.uuidString.lowercased()),
        "p_items": try Self.itemsPayload(action.items),
      ]
    ).execute().value
    switch response.status {
    case "applied":
      let stamps = (response.updatedAt ?? [:]).compactMapValues { WalletJSON.parseTimestamp($0) }
      return .applied(stamps: stamps)
    case "duplicate": return .duplicate
    case "conflict": return .conflict(ids: response.conflicts ?? [])
    default: throw WalletError.invalidArgument("unexpected status from wallet_apply_action: \(response.status)")
    }
  }
}
