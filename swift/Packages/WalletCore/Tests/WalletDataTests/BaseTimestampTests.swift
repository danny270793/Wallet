import Foundation
import Supabase
import Testing
import WalletCore

@testable import WalletData

/// The version a row was last seen at goes from the server's text, to a `Date` (a floating
/// point number), and back to text in the RPC payload. It must come back as the same
/// millisecond the server compares against, or every edit looks like a change made elsewhere.
@Suite struct BaseTimestampTests {
  /// What the server compares: its updatedAt cut to milliseconds, as UTC text.
  private func serverFloor(_ raw: String) -> String { String(raw.prefix(23)) + "Z" }

  private func sentBase(_ date: Date) throws -> String {
    let item = LedgerItem(entity: .transaction, op: .delete, id: "x", base: date)
    guard case .array(let items) = try WalletRepository.itemsPayload([item]),
      case .object(let first) = items.first, case .string(let base) = first["base"]
    else { throw CocoaError(.coderInvalidValue) }
    return base
  }

  @Test func theBaseKeepsTheMillisecondTheServerHas() throws {
    var wrong: [String] = []
    for ms in 0..<1000 {
      let raw = "2026-12-03T19:16:37.\(String(format: "%03d", ms))827+00:00"
      let date = try #require(WalletJSON.parseTimestamp(raw))
      let sent = try sentBase(date)
      if sent != serverFloor(raw) { wrong.append("\(raw) -> \(sent)") }
    }
    #expect(wrong.isEmpty, "\(wrong.count) of 1000 changed millisecond, first: \(wrong.first ?? "")")
  }
}
