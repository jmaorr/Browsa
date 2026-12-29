import SwiftUI
import Account
import SyncWiring

/// Settings › Sync: the optional Browsa account. Signed out, it explains what Sync does and what the server
/// can read; signed in, it shows the account, the sync status, Sign Out and Delete Account.
/// The account is never mentioned anywhere else (not in onboarding).
struct SyncSettings: View {
    @Environment(AccountManager.self) private var account
    /// Nil in a build that can't sign in.
    @Environment(SyncCoordinator.self) private var sync: SyncCoordinator?
    @State private var signingIn = false
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var retrying = false
    @State private var retryMessage: String?

    var body: some View {
        Form {
            switch account.status {
            case .unavailable:
                Section {
                    Text("Sync isn't available in this version of Browsa.")
                        .foregroundStyle(.secondary)
                }
            case .signedOut, .signedOutByChoice, .signedOutAccountDeleted:
                signedOut
            case .sessionLost(let email):
                Section {
                    LabeledContent("Account", value: email)
                    Text("You've been signed out, so Sync is paused. Sign in again to pick it back up. Everything on this Mac is still here.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("") {
                        Button("Sign In Again…") { signingIn = true }
                    }
                }
                accountActions
            case .deletionFinishing(let email):
                Section {
                    LabeledContent("Account", value: email)
                    Text("Your synced data is deleted. We're still closing the account itself, which finishes on its own. Sync is off, and everything on this Mac stays.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let retryMessage {
                        Text(retryMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("") {
                        HStack {
                            if retrying { ProgressView().controlSize(.small) }
                            Button("Try Again") { retryDeletion() }.disabled(retrying)
                            Button("Sign Out") { Task { await account.signOut() } }.disabled(retrying)
                        }
                    }
                }
            case .signedIn(let email):
                Section {
                    LabeledContent("Signed in as", value: email)
                    LabeledContent {
                        if let sync, sync.isRunning {
                            Button("Sync Now") { sync.syncNow() }
                        }
                    } label: {
                        Text(account.isOffline
                             ? String(localized: "Browsa can't reach the server right now. You're still signed in.")
                             : account.syncStatus)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if sync?.backupFolder != nil {
                        Text("Before the first sync, Browsa saved a copy of this Mac's tabs and history, just in case. It's in the before-sync folder next to Browsa's data, in Application Support.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                accountActions
            }
            if account.configuration?.isDevelopmentInstance == true {
                Section {
                    Text("Test build: this account lives on Clerk's development server and the staging sync server.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $signingIn) {
            SignInSheet(email: account.presence.email ?? "")
                .environment(account)
        }
        .sheet(isPresented: $deleting) {
            DeleteAccountSheet()
                .environment(account)
        }
        .confirmationDialog("Sign out of Sync?", isPresented: $confirmSignOut) {
            if let sync, sync.canSendBeforeSignOut {
                Button("Send Changes, Then Sign Out") { Task { await sync.signOut(sendingFirst: true) } }
                Button("Sign Out Now") { Task { await sync.signOut(sendingFirst: false) } }
            } else {
                Button("Sign Out") { Task { await signOut() } }
            }
        } message: {
            if let sync, sync.canSendBeforeSignOut {
                Text("Sync turns off, and everything stays right here on this Mac. \(sync.pendingChanges == 1 ? String(localized: "1 change hasn't") : String(localized: "\(sync.pendingChanges) changes haven't")) been sent yet.")
            } else {
                Text("Sync turns off, and everything stays right here on this Mac.")
            }
        }
        .confirmationDialog("Delete your Browsa account?", isPresented: $confirmDelete) {
            Button("Continue", role: .destructive) { deleting = true }
        } message: {
            Text("This removes your account and everything you've synced. Your tabs stay right here on this Mac. We'll email you a code first.")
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
                    retryMessage = String(localized: "We're still closing the account. It finishes on its own.")
                }
            } catch {
                retryMessage = error.message
            }
            retrying = false
        }
    }

    @ViewBuilder private var signedOut: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pick up where you left off on any of your devices.")
                Text("Your Spaces, tabs, favourites, history and settings are stored on Browsa's server, which can read them. Your passwords, sign-ins and cookies never leave this Mac. Nothing is sent until you sign in.")
                    .font(.caption).foregroundStyle(.secondary)
                if account.status == .signedOutByChoice {
                    Text("You're signed out. Everything is still here on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if account.status == .signedOutAccountDeleted {
                    Text("This account was deleted from another device. Your tabs here are safe.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Account") {
                Button("Turn On Sync…") { signingIn = true }
            }
        }
    }

    @ViewBuilder private var accountActions: some View {
        Section {
            LabeledContent {
                Button("Sign Out…") { confirmSignOut = true }
            } label: {
                Text("Sign out")
                Text("Everything stays on this Mac.").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent {
                Button("Delete Account…", role: .destructive) { confirmDelete = true }
            } label: {
                Text("Delete account")
                Text("Removes your account and everything you've synced.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Email, then code. The logic is `SignInFlow` (shared with iOS).
private struct SignInSheet: View {
    @Environment(AccountManager.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var flow: SignInFlow?
    let email: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // A returning address signs in and a new one makes an account, so the wording names neither.
            // With an address already known (the sign-in lapsed), it really is signing in again.
            Text(email.isEmpty ? String(localized: "Turn On Sync") : String(localized: "Sign In Again")).font(.title2.weight(.semibold))
            if let flow {
                SignInForm(flow: flow, dismiss: { dismiss() })
            } else {
                Text(AccountError.unavailable.message).foregroundStyle(.secondary)
                HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(24)
        .frame(width: 420)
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
        VStack(alignment: .leading, spacing: 12) {
            switch flow.step {
            case .email:
                Text("Enter your email and we'll send you a code. New here? This creates your account.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Email address", text: $flow.email)
                    .textContentType(.emailAddress)
                    .focused($focused)
                    .onSubmit(send)
            case .code, .done:
                Text("Enter the code we sent to \(flow.email.trimmingCharacters(in: .whitespaces)).")
                    .font(.callout).foregroundStyle(.secondary)
                TextField("Code", text: $flow.code)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .onSubmit(verify)
                HStack(spacing: 12) {
                    ResendButton(flow: flow)
                    Button("Use a different email") { flow.useDifferentEmail() }
                        .buttonStyle(.link)
                        .disabled(flow.isWorking)
                }
                .font(.callout)
            }
            if let error = flow.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notice = flow.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if flow.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                if flow.step == .email {
                    Button("Continue", action: send)
                        .keyboardShortcut(.defaultAction)
                        .disabled(flow.isWorking || flow.email.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button("Continue", action: verify)
                        .keyboardShortcut(.defaultAction)
                        .disabled(flow.isWorking || flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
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

/// "Send a new code", counting down until it can.
private struct ResendButton: View {
    let flow: SignInFlow

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let wait = Int(ceil((flow.resendAvailableAt ?? .distantPast).timeIntervalSince(context.date)))
            Button(wait > 0 ? String(localized: "Send a new code (\(wait))") : String(localized: "Send a new code")) {
                Task { await flow.resendCode() }
            }
            .buttonStyle(.link)
            .disabled(!flow.canResend(at: context.date))
        }
    }
}

/// Confirms with a fresh code, then deletes. The logic is `AccountDeletion` (shared with iOS).
private struct DeleteAccountSheet: View {
    @Environment(AccountManager.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var deletion: AccountDeletion?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete Account").font(.title2.weight(.semibold))
            if let deletion {
                DeleteAccountForm(deletion: deletion, dismiss: { dismiss() })
            } else {
                Text(AccountError.notSignedIn.message).foregroundStyle(.secondary)
                HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear {
            guard deletion == nil else { return }
            deletion = account.makeDeletion()
            if let deletion { Task { await deletion.sendCode() } }
        }
    }
}

private struct DeleteAccountForm: View {
    @Bindable var deletion: AccountDeletion
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let result = deletion.resultMessage {
                Text(result).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Done", action: dismiss).keyboardShortcut(.defaultAction)
                }
            } else {
                Text("To make sure it's you, enter the code we sent to \(deletion.email ?? String(localized: "your email address")). Then your account and everything you've synced are deleted. Your tabs stay on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Code", text: $deletion.code)
                    .textContentType(.oneTimeCode)
                    .disabled(deletion.phase != .enterCode)
                    .onSubmit { Task { await deletion.delete() } }
                Button("Send a new code") { Task { await deletion.sendCode() } }
                    .buttonStyle(.link).font(.callout)
                    .disabled(deletion.phase != .enterCode)
                if let error = deletion.errorMessage {
                    Text(error).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if deletion.phase == .sendingCode || deletion.phase == .deleting { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                        .disabled(deletion.phase == .deleting)
                    Button("Delete Account", role: .destructive) { Task { await deletion.delete() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(deletion.phase != .enterCode || deletion.code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
