import SwiftUI

/// A small "Syncing…" capsule at the top of the screen while a sync runs.
/// It tells you the list you see may still change, even when it is empty.
struct SyncingPill: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if model.isSyncing {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(L("syncingBadge"))
          .font(.footnote.weight(.medium))
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .glassEffect(.regular, in: .capsule)
      .padding(.top, 4)
      .transition(.opacity)
    }
  }
}
