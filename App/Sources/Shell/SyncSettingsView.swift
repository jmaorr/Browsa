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
                    Text("Sync is not available in this build of Browsa.")
                        .foregroundStyle(.secondary)
                }
            case .signedOut, .signedOutByChoice, .signedOutAccountDeleted:
                Section {
                    Button("Sign In") { signingIn = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sync keeps your Spaces, tabs, favourites, history and settings the same on your iPhone, iPad and Mac.")
                        Text("To do that, Browsa's server stores them, and the server can read what it stores. Website sign-ins, passwords and cookies never leave this device. Nothing is sent until you sign in.")
                        if account.status == .signedOutByChoice {
                            Text("You signed out. Everything stayed on this device.")
                        } else if account.status == .signedOutAccountDeleted {
                            Text("This account was deleted on another device. Nothing on this device was removed.")
                        }
                    }
                }
            case .sessionLost(let email):
                Section {
                    LabeledContent("Account", value: email)
                    Button("Sign In Again") { signingIn = true }
                } footer: {
                    Text("Your sign-in has ended, so Sync has stopped. Sign in again to carry on. Everything on this device is still here.")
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
                    Text("Your data is deleted. The account itself is being removed; the server finishes this by itself. Sync is off, and what's on this device stays.")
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
                            Text("Before the first sync, Browsa kept a copy of this device's tabs and history in Browser/before-sync, in its own files.")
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
                Text("Sync stops. Your Spaces, tabs, favourites, history and settings stay on this device. \(sync.pendingChanges == 1 ? "1 change hasn't" : "\(sync.pendingChanges) changes haven't") been sent yet.")
            } else {
                Text("Sync stops. Your Spaces, tabs, favourites, history and settings stay on this device.")
            }
        }
        .confirmationDialog("Delete your Browsa account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Continue", role: .destructive) { deleting = true }
        } message: {
            Text("This deletes your account and everything Browsa's server stores for it: the Spaces, tabs, favourites, history and settings it syncs. What's on this device stays. This can't be undone. Next, you'll confirm with a code sent to your email.")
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
                    retryMessage = "The server is still removing the account. It keeps trying by itself."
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
            Text("Everything stays on this device.")
        }
        Section {
            Button("Delete Account", role: .destructive) { confirmDelete = true }
        } footer: {
            Text("Deletes the account and what Browsa's server stores for it.")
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
            .navigationTitle("Sign In to Sync")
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
                    Button("Send Code", action: send)
                        .disabled(flow.isWorking || flow.email.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("Browsa sends you a code; there's no password. A new address makes a new account.")
                }
            case .code, .done:
                Section {
                    TextField("Code", text: $flow.code)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                        .focused($focused)
                        .onSubmit(verify)
                    Button("Sign In", action: verify)
                        .disabled(flow.isWorking || flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("Enter the code sent to \(flow.email.trimmingCharacters(in: .whitespaces)).")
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
                    Text("To check it's you, enter the code sent to \(deletion.email ?? "your email address"). Then your account and everything Browsa's server stores for it are deleted. What's on this device stays.")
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
