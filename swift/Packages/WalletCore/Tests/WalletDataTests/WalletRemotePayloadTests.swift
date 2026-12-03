import Foundation
import Supabase
import Testing
import WalletCore

@testable import WalletData

private let when = Date(timeIntervalSince1970: 1_800_000_000.123)

@Suite struct WalletRemotePayloadTests {
  @Test func itemsGoOutWithTheColumnsTheRpcReads() throws {
    let t = Transaction(
      id: "x", userId: "u", accountId: "acc", description: "Coffee", transactedAt: when, value: -4,
      createdAt: when, updatedAt: when)
    let item = LedgerItem(
      entity: .transaction, op: .upsert, id: "x", base: when, row: LedgerItem.transactionRow(t))
    let payload = try WalletRepository.itemsPayload([item])

    guard case .array(let items) = payload, case .object(let first) = items.first else {
      Issue.record("payload is not an array of objects")
      return
    }
    #expect(first["entity"] == .string("transaction"))
    #expect(first["op"] == .string("upsert"))
    #expect(first["id"] == .string("x"))
    // Millisecond precision. Written literally: the plain date formatter cuts .123 to .122.
    #expect(first["base"] == .string("2027-01-15T08:00:00.123Z"))

    guard case .object(let row) = first["row"] else {
      Issue.record("row is not an object")
      return
    }
    #expect(row["accountId"] == .string("acc"))
    #expect(row["cardId"] == .null)
    #expect(row["value"] == .integer(-4) || row["value"] == .double(-4))
    #expect(row["deletedAt"] == .null)
  }

  @Test func aNewRowSendsNoBase() throws {
    let item = LedgerItem(entity: .credit, op: .upsert, id: "c", base: nil, row: LedgerItem.creditRow(
      WalletCredit(id: "c", userId: "u", transactedAt: when, graceMonths: 0, termMonths: 3, createdAt: when, updatedAt: when)))
    guard case .array(let items) = try WalletRepository.itemsPayload([item]), case .object(let first) = items.first else {
      Issue.record("payload is not an array of objects")
      return
    }
    #expect(first["base"] == nil || first["base"] == .null)
  }
}
