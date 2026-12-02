import SwiftUI
import Account
import SyncWiring

/// Settings › Sync: the optional Browsa account. Signed out, it explains what Sync does and what the server
/// can read; signed in, it shows the account, the sync status, Sign Out and Delete Account.
/// The account is never mentioned anywhere else (not in onboarding).
struct SyncSettingsView: View {
    @Environment(AccountManager.self) private var account
    /// Nil in a build that can't sign in.
    @Environment(SyncCoordinator.self) private var sync: SyncCoordinator?
    @State private var signingIn = false
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var retrying = false
    @State private var retryMessage: String?

    /// The value shown beside "Sync" in Settings.
    static func summary(_ status: AccountManager.Status) -> String {
        switch status {
        case .unavailable: "Not available"
        case .signedOut, .signedOutByChoice, .signedOutAccountDeleted: "Off"
        case .signedIn: "On"
        case .sessionLost: "Signed out"
        case .deletionFinishing: "Off"
        }
    }

    var body: some View {
        Form {
            switch account.status {
            case .unavailable:
                Section {
                    Text("Sync isn't available in this version of Browsa.")
                        .foregroundStyle(.secondary)
                }
            case .signedOut, .signedOutByChoice, .signedOutAccountDeleted:
                Section {
                    Button("Turn On Sync") { signingIn = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pick up where you left off on any of your devices.")
                        Text("Your Spaces, tabs, favourites, history and settings are stored on Browsa's server, which can read them. Your passwords, sign-ins and cookies never leave this \(ThisDevice.name). Nothing is sent until you sign in.")
                        if account.status == .signedOutByChoice {
                            Text("You're signed out. Everything is still here on this \(ThisDevice.name).")
                        } else if account.status == .signedOutAccountDeleted {
                            Text("This account was deleted from another device. Your tabs here are safe.")
                        }
                    }
                }
            case .sessionLost(let email):
                Section {
                    LabeledContent("Account", value: email)
                    Button("Sign In Again") { signingIn = true }
                } footer: {
                    Text("You've been signed out, so Sync is paused. Sign in again to pick it back up. Everything on this \(ThisDevice.name) is still here.")
                }
                accountActions
            case .deletionFinishing(let email):
                Section {
                    LabeledContent("Account", value: email)
                    Button("Try Again") { retryDeletion() }.disabled(retrying)
                    Button("Sign Out") { Task { await account.signOut() } }.disabled(retrying)
                    if retrying { ProgressView() }
                    if let retryMessage { Text(retryMessage).foregroundStyle(.secondary) }
                } footer: {
                    Text("Your synced data is deleted. We're still closing the account itself, which finishes on its own. Sync is off, and everything on this \(ThisDevice.name) stays.")
                }
            case .signedIn(let email):
                Section {
                    LabeledContent("Signed in as", value: email)
                    if let sync, sync.isRunning {
                        Button("Sync Now") { sync.syncNow() }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.isOffline ? "Browsa can't reach the server right now. You're still signed in." : account.syncStatus)
                        if sync?.backupFolder != nil {
                            Text("Before the first sync, Browsa saved a copy of this \(ThisDevice.name)'s tabs and history, just in case. It's in Browser/before-sync, in Browsa's own files.")
                        }
                    }
                }
                accountActions
            }
            if account.configuration?.isDevelopmentInstance == true {
                Section {} footer: {
                    Text("Test build: this account lives on Clerk's development server and the staging sync server.")
                }
            }
        }
        .navigationTitle("Sync")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $signingIn) {
            SignInSheet(email: account.presence.email ?? "")
                .environment(account)
        }
        .sheet(isPresented: $deleting) {
            DeleteAccountSheet()
                .environment(account)
        }
        .confirmationDialog("Sign out of Sync?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            if let sync, sync.canSendBeforeSignOut {
                Button("Send Changes, Then Sign Out") { Task { await sync.signOut(sendingFirst: true) } }
                Button("Sign Out Now") { Task { await sync.signOut(sendingFirst: false) } }
            } else {
                Button("Sign Out") { Task { await signOut() } }
            }
        } message: {
            if let sync, sync.canSendBeforeSignOut {
                Text("Sync turns off, and everything stays right here on this \(ThisDevice.name). \(sync.pendingChanges == 1 ? "1 change hasn't" : "\(sync.pendingChanges) changes haven't") been sent yet.")
            } else {
                Text("Sync turns off, and everything stays right here on this \(ThisDevice.name).")
            }
        }
        .confirmationDialog("Delete your Browsa account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Continue", role: .destructive) { deleting = true }
        } message: {
            Text("This removes your account and everything you've synced. Your tabs stay right here on this \(ThisDevice.name). We'll email you a code first.")
        }
    }

    /// Through sync when there is a coordinator, so it stops first and drops what was waiting.
    private func signOut() async {
        if let sync { await sync.signOut(sendingFirst: false) } else { await account.signOut() }
    }

    private func retryDeletion() {
        retrying = true
        retryMessage = nil
        Task {
            do throws(AccountError) {
                if try await account.retryDeletion() == .dataDeletedAccountPending {
                    retryMessage = "We're still closing the account. It finishes on its own."
                }
            } catch {
                retryMessage = error.message
            }
            retrying = false
        }
    }

    @ViewBuilder private var accountActions: some View {
        Section {
            Button("Sign Out") { confirmSignOut = true }
        } footer: {
            Text("Everything stays on this \(ThisDevice.name).")
        }
        Section {
            Button("Delete Account", role: .destructive) { confirmDelete = true }
        } footer: {
            Text("Removes your account and everything you've synced.")
        }
    }
}

/// Email, then code. The logic is `SignInFlow` (shared with the Mac).
private struct SignInSheet: View {
    @Environment(AccountManager.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var flow: SignInFlow?
    let email: String

    var body: some View {
        NavigationStack {
            Group {
                if let flow {
                    SignInForm(flow: flow, dismiss: { dismiss() })
                } else {
                    Text(AccountError.unavailable.message).foregroundStyle(.secondary)
                }
            }
            // A returning address signs in and a new one makes an account, so the wording names neither.
            // With an address already known (the sign-in lapsed), it really is signing in again.
            .navigationTitle(email.isEmpty ? "Turn On Sync" : "Sign In Again")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onAppear {
            guard flow == nil else { return }
            flow = account.makeSignInFlow()
            flow?.email = email
        }
    }
}

private struct SignInForm: View {
    @Bindable var flow: SignInFlow
    let dismiss: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            switch flow.step {
            case .email:
                Section {
                    TextField("Email address", text: $flow.email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(send)
                    Button("Continue", action: send)
                        .disabled(flow.isWorking || flow.email.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("Enter your email and we'll send you a code. New here? This creates your account.")
                }
            case .code, .done:
                Section {
                    TextField("Code", text: $flow.code)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                        .focused($focused)
                        .onSubmit(verify)
                    Button("Continue", action: verify)
                        .disabled(flow.isWorking || flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("Enter the code we sent to \(flow.email.trimmingCharacters(in: .whitespaces)).")
                }
                Section {
                    ResendButton(flow: flow)
                    Button("Use a Different Email") { flow.useDifferentEmail() }
                        .disabled(flow.isWorking)
                }
            }
            if flow.isWorking || flow.errorMessage != nil || flow.notice != nil {
                Section {
                    if flow.isWorking { ProgressView() }
                    if let error = flow.errorMessage {
                        Text(error).foregroundStyle(.red)
                    } else if let notice = flow.notice {
                        Text(notice).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: flow.step) {
            focused = true
            if flow.step == .done { dismiss() }
        }
    }

    private func send() { Task { await flow.sendCode() } }
    private func verify() { Task { await flow.verify() } }
}

/// "Send a New Code", counting down until it can.
private struct ResendButton: View {
    let flow: SignInFlow

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let wait = Int(ceil((flow.resendAvailableAt ?? .distantPast).timeIntervalSince(context.date)))
            Button(wait > 0 ? "Send a New Code (\(wait))" : "Send a New Code") {
                Task { await flow.resendCode() }
            }
            .disabled(!flow.canResend(at: context.date))
        }
    }
}

/// Confirms with a fresh code, then deletes. The logic is `AccountDeletion` (shared with the Mac).
private struct DeleteAccountSheet: View {
    @Environment(AccountManager.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var deletion: AccountDeletion?

    var body: some View {
        NavigationStack {
            Group {
                if let deletion {
                    DeleteAccountForm(deletion: deletion)
                } else {
                    Text(AccountError.notSignedIn.message).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Delete Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(deletion?.resultMessage == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(deletion?.phase == .deleting)
                }
            }
        }
        .interactiveDismissDisabled(deletion?.phase == .deleting)
        .onAppear {
            guard deletion == nil else { return }
            deletion = account.makeDeletion()
            if let deletion { Task { await deletion.sendCode() } }
        }
    }
}

private struct DeleteAccountForm: View {
    @Bindable var deletion: AccountDeletion

    var body: some View {
        Form {
            if let result = deletion.resultMessage {
                Section {
                    Text(result)
                }
            } else {
                Section {
                    TextField("Code", text: $deletion.code)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                        .disabled(deletion.phase != .enterCode)
                    Button("Delete Account", role: .destructive) { Task { await deletion.delete() } }
                        .disabled(deletion.phase != .enterCode || deletion.code.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("To make sure it's you, enter the code we sent to \(deletion.email ?? "your email address"). Then your account and everything you've synced are deleted. Your tabs stay on this \(ThisDevice.name).")
                }
                Section {
                    Button("Send a New Code") { Task { await deletion.sendCode() } }
                        .disabled(deletion.phase != .enterCode)
                    if deletion.phase == .sendingCode || deletion.phase == .deleting { ProgressView() }
                    if let error = deletion.errorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
        }
    }
}
