import StoreKit
import SwiftUI
import WalletCore
import WalletData

struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(Preferences.self) private var prefs
  @State private var changingEmail = false
  @State private var changingPassword = false
  @State private var confirmSignOut = false
  @State private var notice: String?
  @Environment(\.requestReview) private var requestReview

  var body: some View {
    @Bindable var prefs = prefs
    Form {
      if model.isDemo {
        Section {
          Label {
            VStack(alignment: .leading, spacing: 2) {
              Text(L("swiftDemoBannerTitle")).font(.headline)
              Text(L("swiftDemoBannerBody")).font(.caption).foregroundStyle(.secondary)
            }
          } icon: {
            Image(systemName: "sparkles").foregroundStyle(.tint)
          }
        }
      }
      Section(L("settingsProfileSection")) {
        LabeledContent(L("email"), value: model.repo?.email ?? "")
        // A demo has no account to edit.
        if !model.isDemo {
          Button(L("settingsChangeEmail")) { changingEmail = true }
          Button {
            changingPassword = true
          } label: {
            VStack(alignment: .leading) {
              Text(L("settingsChangePassword"))
              Text(L("settingsChangePasswordSubtitle")).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }

      Section(L("settingsSecuritySection")) {
        Toggle(isOn: Binding(get: { prefs.biometricUnlock }, set: { on in Task { await setBiometric(on) } })) {
          VStack(alignment: .leading) {
            Text(L("settingsBiometricUnlockTitle"))
            Text(L(prefs.biometricAvailable ? "settingsBiometricUnlockSubtitle" : "settingsBiometricUnavailable"))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        .disabled(!prefs.biometricAvailable && !prefs.biometricUnlock)
      }

      Section(L("settingsAppearance")) {
        Picker(L("settingsLanguage"), selection: $prefs.language) {
          ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
        }
        Picker(L("settingsTheme"), selection: $prefs.theme) {
          ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
        }
      }

      if !model.isDemo {
        Section {
          Button {
            Task { await model.syncNow() }
          } label: {
            HStack {
              Label(L("settingsSyncNow"), systemImage: "arrow.triangle.2.circlepath")
              Spacer()
              if model.isSyncing { ProgressView() }
            }
          }
          .disabled(model.isSyncing || !model.isOnline)
          LabeledContent(
            L("settingsLastSync"),
            value: model.lastSyncedAt.map { $0.formatted(date: .abbreviated, time: .shortened) }
              ?? L("settingsSyncNever"))
        } header: {
          Text(L("settingsDataSection"))
        }
      }

      Section(L("settingsAboutSection")) {
        NavigationLink(L("settingsAboutApp")) { LegalView(kind: .about) }
        Button(L("rateApp")) { requestReview() }
        NavigationLink(L("settingsPrivacyPolicy")) { LegalView(kind: .privacy) }
        NavigationLink(L("settingsTermsOfUse")) { LegalView(kind: .terms) }
      }

      Section {
        Button(L(model.isDemo ? "swiftDemoExit" : "signOut"), role: .destructive) { confirmSignOut = true }
          .frame(maxWidth: .infinity)
      }
    }
    .navigationTitle(L("settings"))
    .confirmationDialog(L(model.isDemo ? "swiftDemoExit" : "signOut"), isPresented: $confirmSignOut) {
      Button(L(model.isDemo ? "swiftDemoExit" : "signOut"), role: .destructive) { Task { await model.signOut() } }
    } message: {
      // Signing out erases the device copy: say so when something has not been sent yet.
      if !model.isDemo, model.unsentCount > 0 {
        Text(L("ledgerUnsentOnSignOut", model.unsentCount))
      }
    }
    .sheet(isPresented: $changingEmail) { ChangeEmailSheet { notice = L("settingsChangeEmailSuccess") } }
    .sheet(isPresented: $changingPassword) { ChangePasswordSheet { notice = L("settingsChangePasswordSuccess") } }
    .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
      Button(L("dialogClose"), role: .cancel) {}
    }
  }

  private func setBiometric(_ on: Bool) async {
    if !on {
      prefs.biometricUnlock = false
      return
    }
    guard prefs.biometricAvailable else {
      notice = L("settingsBiometricUnavailable")
      return
    }
    if await prefs.authenticate(reason: L("settingsBiometricAuthReason")) { prefs.biometricUnlock = true }
  }
}

struct ChangeEmailSheet: View {
  @Environment(AppModel.self) private var model
  let onDone: () -> Void
  @State private var email = ""
  @State private var error: String?

  var body: some View {
    let t = email.trimmingCharacters(in: .whitespaces)
    let valid = t.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
    EditorForm(title: L("settingsChangeEmailDialogTitle"), canSave: valid) {
      if t.lowercased() == model.repo?.email?.lowercased() {
        error = L("settingsChangeEmailSameAsCurrent")
        return false
      }
      do {
        try await model.repo?.updateEmail(t)
        onDone()
        return true
      } catch {
        self.error = L("unexpectedError")
        return false
      }
    } content: {
      TextField(L("settingsNewEmailLabel"), text: $email)
        .textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never)
      if !t.isEmpty && !valid { Text(L("settingsChangeEmailInvalid")).font(.caption).foregroundStyle(.red) }
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }
    .presentationDetents([.medium])
  }
}

struct ChangePasswordSheet: View {
  @Environment(AppModel.self) private var model
  let onDone: () -> Void
  @State private var password = ""
  @State private var confirm = ""
  @State private var error: String?

  var body: some View {
    let tooShort = !password.isEmpty && password.count < 6
    let mismatch = !confirm.isEmpty && confirm != password
    EditorForm(title: L("settingsChangePasswordDialogTitle"), canSave: password.count >= 6 && confirm == password) {
      do {
        try await model.repo?.updatePassword(password)
        onDone()
        return true
      } catch {
        self.error = L("unexpectedError")
        return false
      }
    } content: {
      SecureField(L("settingsNewPasswordLabel"), text: $password).textContentType(.newPassword)
      if tooShort { Text(L("settingsPasswordTooShort")).font(.caption).foregroundStyle(.red) }
      SecureField(L("settingsConfirmNewPasswordLabel"), text: $confirm).textContentType(.newPassword)
      if mismatch { Text(L("settingsPasswordsDoNotMatch")).font(.caption).foregroundStyle(.red) }
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }
    .presentationDetents([.medium])
  }
}

/// Offline cache files with sizes, sortable by date, size or name.
