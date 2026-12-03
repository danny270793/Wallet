import SwiftUI
import WalletCore
import WalletData

/// What is waiting to be sent, and the changes the server refused because the same
/// record changed somewhere else. For each of those the user chooses a version.
struct SyncView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var ledger: LocalLedger?
  @State private var sending = false

  var body: some View {
    NavigationStack {
      List {
        if model.ledgerConflicts.isEmpty && model.ledgerPending == 0 {
          Section { Label(L("ledgerAllSent"), systemImage: "checkmark.circle") }
        }
        if !model.ledgerConflicts.isEmpty {
          Section {
            ForEach(model.ledgerConflicts) { action in conflictRow(action) }
          } header: {
            Text(L("ledgerConflictSection"))
          } footer: {
            Text(L("ledgerConflictExplain"))
          }
        }
        if let ledger {
          let waiting = ledger.outbox.filter { $0.status == .pending }
          if !waiting.isEmpty {
            Section(L("ledgerWaitingSection")) {
              ForEach(waiting) { action in actionLines(action, ledger: ledger) }
            }
          }
        }
        if model.ledgerPending > 0 && model.isOnline {
          Section {
            Button(L("ledgerSendNow")) { Task { await send() } }.disabled(sending)
          }
        }
      }
      .navigationTitle(L("ledgerSyncTitle"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button(L("done")) { dismiss() } }
      .task(id: model.dataVersion) { ledger = await model.currentLedger() }
    }
  }

  private func send() async {
    sending = true
    await model.syncNow()
    sending = false
  }

  @ViewBuilder
  private func conflictRow(_ action: LedgerAction) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let ledger { actionLines(action, ledger: ledger) }
      HStack {
        Button(L("ledgerKeepMine")) { Task { await model.keepMine(action.id) } }
          .buttonStyle(.borderedProminent)
        Button(L("ledgerUseServer")) { Task { await model.useServer(action.id) } }
          .buttonStyle(.bordered)
      }
    }
    .padding(.vertical, 4)
  }

  /// One line per row the action touches: what it says now, or that it deletes it.
  @ViewBuilder
  private func actionLines(_ action: LedgerAction, ledger: LocalLedger) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(action.items.enumerated()), id: \.offset) { _, item in
        let row = ledger.transactions[item.id]
        let name = row?.description ?? row?.categoryName ?? action.label
        if item.op == .delete {
          Text(L("ledgerDeleteLine", name)).font(.subheadline)
        } else if let row {
          HStack {
            Text(name).font(.subheadline)
            Spacer()
            Text(Money.text(row.value)).font(.subheadline.monospacedDigit())
          }
        }
      }
    }
  }
}
