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

/// Email, then code: a heading for each step, fields that look like fields, and one button that
/// does the step. The secondary actions are plain text buttons under it.
private struct SignInForm: View {
    @Bindable var flow: SignInFlow
    let dismiss: () -> Void
    @FocusState private var focused: Bool

    /// Clerk's email codes are six digits.
    private static let codeLength = 6

    private var trimmedEmail: String { flow.email.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                switch flow.step {
                case .email: emailStep
                case .code, .done: codeStep
                }
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .animation(Motion.snappy, value: flow.step)
            .animation(Motion.snappy, value: flow.errorMessage)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focused = true }
        .onChange(of: flow.step) {
            focused = true
            if flow.step == .done { dismiss() }
        }
    }

    // MARK: Email

    @ViewBuilder private var emailStep: some View {
        header(symbol: "arrow.triangle.2.circlepath",
               title: "Sync your tabs",
               detail: "Your Spaces, tabs and favourites, the same on every device. Enter your email and we'll send you a code. New here? This makes your account.")

        VStack(alignment: .leading, spacing: 8) {
            Text("Email").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Image(systemName: "envelope").foregroundStyle(.secondary)
                TextField("you@example.com", text: $flow.email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focused)
                    .onSubmit(send)
                if !flow.email.isEmpty, focused {
                    Button { flow.email = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                        .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .fieldBox(focused: focused, error: flow.errorMessage != nil)
            .contentShape(.rect)
            .onTapGesture { focused = true }
            message
        }

        primaryButton("Send Code", action: send, disabled: trimmedEmail.isEmpty)
    }

    // MARK: Code

    @ViewBuilder private var codeStep: some View {
        header(symbol: "envelope.badge",
               title: "Check your email",
               detail: "We sent a \(Self.codeLength)-digit code to \(trimmedEmail). It may take a minute to arrive.")

        VStack(alignment: .leading, spacing: 8) {
            CodeBoxes(code: $flow.code, length: Self.codeLength, focused: $focused,
                      error: flow.errorMessage != nil)
                .onChange(of: flow.code) { _, code in
                    // All the digits are in, typed or filled from Mail: check it straight away.
                    if code.count == Self.codeLength, !flow.isWorking { verify() }
                }
            message
        }

        primaryButton("Continue", action: verify, disabled: flow.code.count < Self.codeLength)

        HStack(spacing: 18) {
            ResendButton(flow: flow)
            Button("Use a Different Email") { flow.useDifferentEmail() }
                .disabled(flow.isWorking)
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .frame(maxWidth: .infinity)
    }

    // MARK: Parts

    private func header(symbol: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 48, height: 48)
                .background(.tint.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
            Text(title).font(.title2.weight(.bold))
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    /// The error under the field, or a quieter notice ("We sent a new code").
    @ViewBuilder private var message: some View {
        if let error = flow.errorMessage {
            Label(error, systemImage: "exclamationmark.circle.fill")
                .font(.footnote).foregroundStyle(.red)
                .transition(.opacity)
        } else if let notice = flow.notice {
            Text(notice).font(.footnote).foregroundStyle(.secondary)
                .transition(.opacity)
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void, disabled: Bool) -> some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(flow.isWorking ? 0 : 1)
                if flow.isWorking { ProgressView() }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(disabled || flow.isWorking)
    }

    private func send() {
        guard !trimmedEmail.isEmpty, !flow.isWorking else { return }
        Task { await flow.sendCode() }
    }

    private func verify() {
        guard !flow.code.isEmpty, !flow.isWorking else { return }
        Task { await flow.verify() }
    }
}

/// A code as a row of digit boxes. One real text field sits underneath, so the keyboard, paste and
/// "From Mail" autofill all work as usual; the boxes only show what's in it.
private struct CodeBoxes: View {
    @Binding var code: String
    let length: Int
    var focused: FocusState<Bool>.Binding
    let error: Bool

    var body: some View {
        let digits = Array(code)
        ZStack {
            TextField("", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .focused(focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .accessibilityLabel("Code")
                .onChange(of: code) { _, typed in
                    let kept = String(typed.filter(\.isNumber).prefix(length))
                    if kept != typed { code = kept }
                }
            HStack(spacing: 8) {
                ForEach(0..<length, id: \.self) { i in
                    let isNext = focused.wrappedValue && i == min(digits.count, length - 1)
                    Text(i < digits.count ? String(digits[i]) : "")
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .fieldBox(focused: isNext, error: error)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .onTapGesture { focused.wrappedValue = true }
    }
}

private extension View {
    /// A text field's box: filled, outlined, and outlined in the accent colour (or red) while it matters.
    func fieldBox(focused: Bool, error: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return background(Color(.secondarySystemBackground), in: shape)
            .overlay(shape.strokeBorder(error ? Color.red : focused ? Color.accentColor : Color(.separator),
                                        lineWidth: error || focused ? 2 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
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
