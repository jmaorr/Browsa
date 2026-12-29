import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// A page's dialog, sign-in or permission request. Always names the site, so a page can't pass
/// itself off as the browser.
struct PromptSheet: View {
    @Environment(Browser.self) private var browser
    let prompt: Prompt
    @State private var text = ""
    @State private var user = ""
    @State private var password = ""

    var body: some View {
        if case .openApp(let app, let appURL, let host) = prompt.kind {
            OpenAppSheet(app: app, appURL: appURL, host: host) { browser.answer($0) }
        } else {
            dialog
        }
    }

    private var dialog: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            if let message, !message.isEmpty {
                ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
            }
            fields
            // The same large glass buttons as the system's own alerts and `OpenAppSheet`, sharing the width.
            HStack(spacing: 8) {
                if showsCancel {
                    Button { browser.answer(.cancel) } label: { Text(cancelTitle).frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
                Button { browser.answer(okResponse) } label: { Text(okTitle).frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if case .dialog(.prompt(_, _, let d)) = prompt.kind { text = d }
        }
    }

    private var title: String {
        switch prompt.kind {
        case .dialog(.alert(let host, _)), .dialog(.confirm(let host, _)), .dialog(.prompt(let host, _, _)):
            String(localized: "\(host) says")
        case .dialog(.credentials(let host, _)):
            String(localized: "Sign in to \(host)")
        case .permission(let p, let host):
            String(localized: "Allow \(host) to \(p.phrase)?")
        case .openApp(let app, _, let host):
            String(localized: "Allow \(host) to open \(app)?")
        case .agent(let caller, _, let host):
            String(localized: "Let \(caller) act on \(host)?")
        }
    }

    private var message: String? {
        switch prompt.kind {
        case .dialog(.alert(_, let m)), .dialog(.confirm(_, let m)), .dialog(.prompt(_, let m, _)): m
        case .dialog(.credentials(_, let realm)): realm.map { String(localized: "The site says: “\($0)”") }
        case .permission, .openApp: String(localized: "You can change this later in Settings.")
        case .agent(_, let action, _):
            String(localized: "It wants to \(AgentAsk.phrase(action)). It works as you, in the Agent space where you can watch. You can take this back in Library › Agents, and Stop pauses every agent.")
        }
    }

    @ViewBuilder private var fields: some View {
        switch prompt.kind {
        case .dialog(.prompt):
            TextField("", text: $text).textFieldStyle(.roundedBorder)
        case .dialog(.credentials):
            TextField("User name", text: $user).textFieldStyle(.roundedBorder).textContentType(.username)
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder).textContentType(.password)
        default:
            EmptyView()
        }
    }

    private var showsCancel: Bool {
        if case .dialog(.alert) = prompt.kind { return false }
        return true
    }

    private var cancelTitle: String {
        if case .permission = prompt.kind { return String(localized: "Don't Allow") }
        if case .openApp = prompt.kind { return String(localized: "Don't Allow") }
        if case .agent = prompt.kind { return String(localized: "Don't Allow") }
        return String(localized: "Cancel")
    }

    private var okTitle: String {
        switch prompt.kind {
        case .permission: String(localized: "Allow")
        case .openApp(let app, _, _): String(localized: "Open \(app)")
        case .agent: String(localized: "Allow on This Site")
        case .dialog(.credentials): "Sign In"
        default: String(localized: "OK")
        }
    }

    private var okResponse: EngineDialogResponse {
        switch prompt.kind {
        case .dialog(.prompt): .text(text)
        case .dialog(.credentials): .credentials(user: user, password: password)
        default: .ok
        }
    }
}

/// A site handing a link to an app on this Mac (Slite, Zoom, Figma). Laid out like a macOS alert:
/// the app's icon and the question centred, then four large rounded glass buttons in two rows:
/// this time (Open, Not Now) above every time for this site (Always Open, Don't Open). Open is the
/// default (Return), Not Now answers Esc.
struct OpenAppSheet: View {
    let app: String
    let appURL: URL
    let host: String
    let answer: (EngineDialogResponse) -> Void
    private var hasSite: Bool { host != Prompt.Kind.noSite }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                    .resizable()
                    .frame(width: 64, height: 64)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                Text("Open in \(app)?")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("\(host) wants to open this link in \(app).")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Button { answer(.ok) } label: { Text("Open").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                    Button { answer(.cancel) } label: { Text("Not Now").frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
                if hasSite {
                    GridRow {
                        Button { answer(Prompt.alwaysOpen) } label: { Text("Always Open").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                        Button { answer(Prompt.neverOpen) } label: { Text("Don\u{2019}t Open").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                    }
                }
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            if hasSite {
                Text("Always Open and Don\u{2019}t Open are remembered for \(host). Change them from the site menu or Settings › Privacy.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 360)
    }
}

/// Today tabs that were archived after going unused.
struct ArchiveSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Archived Tabs").font(.headline)
                Spacer()
                Button("Clear All") { browser.library.clearArchive() }
                    .disabled(browser.archive.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            if browser.archive.isEmpty {
                // Never (iOS's choice, which may arrive by sync) has no hours to count, and Int() of it would crash.
                Text(ArchiveRules.wholeHours(browser.settings.archiveAfterHours).map {
                    String(localized: "Today tabs you haven't used for \($0) hours move here.")
                } ?? String(localized: "Today tabs aren't archived on their own."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(30)
            } else {
                List(browser.archive) { tab in
                    HStack(spacing: 10) {
                        TabIcon(tab: tab, size: 16)
                        VStack(alignment: .leading) {
                            Text(tab.displayTitle).lineLimit(1)
                            Text(tab.lastActive, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restore") { browser.restoreFromArchive(tab); dismiss() }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(width: 460, height: 420)
    }
}
