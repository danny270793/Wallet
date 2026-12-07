import Foundation
import WalletCore

/// The queued path: each write becomes one action on the device ledger, which is
/// shown at once and sent to the server by `LedgerSync`.
extension WalletRepository {
  /// Saves [d] as a new row (id nil) or as an update of [id].
  func queueSave(id: String?, _ d: TransactionDraft, sync: LedgerSync) async throws {
    let rowId = id ?? UUID().uuidString.lowercased()
    let previous = id == nil ? nil : await sync.current.transactions[rowId]
    let (action, row) = LedgerBuilders.saveTransaction(
      id: rowId, userId: try requireUser(), draft: d, base: previous?.updatedAt, now: .now, previous: previous)
    try await sync.enqueue(action, transactions: [row])
    sendInBackground(sync)
  }

  /// Soft-deletes [id] on the device, then tries to send it.
  func queueDelete(id: String, sync: LedgerSync) async throws {
    let base = await sync.current.transactions[id]?.updatedAt
    try await sync.enqueue(LedgerBuilders.deleteTransaction(id: id, base: base))
    sendInBackground(sync)
  }

  /// Sends what is queued without making the caller wait: the change is already on the device and on screen,
  /// so a slow connection only delays the upload. The screens are told to reload when it finishes.
  func sendInBackground(_ sync: LedgerSync) {
    Task.detached { [self] in
      _ = await sync.sync()
      await notifyDataRefreshed()
    }
  }

  /// Fills the account, card, category and tag names that rows created on this
  /// device do not have yet. Names come from the same lists the screens use.
  func named(_ rows: [Transaction]) async -> [Transaction] {
    let accounts = (try? await self.accounts().value) ?? []
    let cards = (try? await self.cards().value) ?? []
    let categories = (try? await self.categories().value) ?? []
    let tags = (try? await self.tags().value) ?? []
    return rows.map { row in
      var t = row
      if t.accountName == nil, let id = t.accountId { t.accountName = accounts.first { $0.id == id }?.name }
      if t.cardName == nil, let id = t.cardId { t.cardName = cards.first { $0.id == id }?.name }
      if t.categoryName == nil, let id = t.categoryId { t.categoryName = categories.first { $0.id == id }?.name }
      if t.tagName == nil, let id = t.tagId { t.tagName = tags.first { $0.id == id }?.name }
      return t
    }
  }
}
