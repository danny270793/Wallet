import SwiftUI

/// A thin strip at the top of the app that shows only when something is not sent yet,
/// the device is offline with changes saved, or a change needs a decision.
/// Tapping it opens the sync screen.
struct SyncBanner: View {
  @Environment(AppModel.self) private var model
  @State private var showing = false

  var body: some View {
    if let (text, icon, tint) = content {
      Button { showing = true } label: {
        Label(text, systemImage: icon)
          .font(.footnote.weight(.medium))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
          .background(tint.opacity(0.18))
          .foregroundStyle(tint)
      }
      .buttonStyle(.plain)
      .sheet(isPresented: $showing) { SyncView() }
    }
  }

  private var content: (String, String, Color)? {
    if !model.ledgerConflicts.isEmpty {
      return (L("ledgerBannerConflict", model.ledgerConflicts.count), "exclamationmark.triangle", .orange)
    }
    if model.ledgerPending > 0 {
      return model.isOnline
        ? (L("ledgerBannerPending", model.ledgerPending), "arrow.triangle.2.circlepath", .blue)
        : (L("ledgerBannerOffline", model.ledgerPending), "wifi.slash", .gray)
    }
    return nil
  }
}
