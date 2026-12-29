import SwiftUI
import AppKit
import BrowserEngine

// Getting 1Password's extension to unlock with the 1Password app. Two things can stand in the way, and
// each gets a card at the bottom of the sidebar, in place of any announcement:
//
// 1. The extension was added before Browsa served Chrome's extension addresses. 1Password's app only
//    talks to its extension at chrome-extension://<id>/, so it needs moving. One button moves it; what
//    it kept stays at the old address, so you sign in to it once.
// 2. 1Password's app doesn't know Browsa as a browser. It refuses until you add Browsa under
//    1Password › Settings › Browser. The refusal comes through the engine (ExtensionNativeHosts), and
//    so does the first connection the app keeps open, which ticks the card off.
//
// Both only show when the 1Password app is on this Mac: without it there's nothing to unlock with.

@MainActor @Observable
final class OnePasswordSetup {
    static let shared = OnePasswordSetup()
    static let catalogID = "chrome:aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    static let appBundleID = "com.1password.1password"

    enum Stage: String, CaseIterable { case move, signIn, addBrowser, done }

    /// Help › Preview 1Password Card (Debug builds): shows a card whatever the real state, and its
    /// buttons step through the flow without moving the extension.
    var preview: Stage? {
        didSet { if preview == .done { finishPreviewSoon() } }
    }

    /// The app refused Browsa and hasn't accepted it since. Kept across launches.
    private(set) var refused: Bool {
        didSet { UserDefaults.standard.set(refused, forKey: Self.refusedKey) }
    }
    /// Moved this session: sign in once.
    private(set) var moved = false
    /// Accepted just now, after refusing: the card shows its ticks for a moment, then goes.
    private(set) var accepted = false
    private var dismissed: Set<String> {
        didSet { UserDefaults.standard.set(Array(dismissed).sorted(), forKey: Self.dismissedKey) }
    }
    /// The engine's address record isn't observable; bumped when it changes.
    private var revision = 0
    private(set) var appURL: URL?

    private static let refusedKey = "onePassword.appRefused"
    private static let dismissedKey = "onePassword.dismissedCards"

    private init() {
        refused = UserDefaults.standard.bool(forKey: Self.refusedKey)
        dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? [])
        appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID)
    }

    /// The card to show now, if any.
    func stage(in library: Library) -> Stage? {
        _ = revision
        if let preview { return preview }
        guard appURL != nil, library.extensions.contains(where: { $0.id == Self.catalogID }) else { return nil }
        let next: Stage? = if accepted { .done }
            else if moved { .signIn }
            else if library.engine.extensionUsesOldAddress(id: Self.catalogID) { .move }
            else if refused { .addBrowser }
            else { nil }
        guard let next, next == .done || !dismissed.contains(next.rawValue) else { return nil }
        return next
    }

    /// What the 1Password app said, through the extension's connection to it.
    func heard(trusted: Bool) {
        appURL = appURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID)
        if trusted {
            guard refused else { return }
            withAnimation(Motion.snappy) {
                refused = false
                accepted = true
            }
            Task {
                try? await Task.sleep(for: .seconds(5))
                withAnimation(Motion.snappy) { accepted = false }
            }
        } else if !refused {
            withAnimation(Motion.spring) { refused = true }
        }
    }

    private func finishPreviewSoon() {
        Task {
            try? await Task.sleep(for: .seconds(5))
            if preview == .done { withAnimation(Motion.snappy) { preview = nil } }
        }
    }

    /// A card's button while previewing: on to the next card.
    func advancePreview() {
        guard let preview, let i = Stage.allCases.firstIndex(of: preview) else { return }
        let next = Stage.allCases.index(after: i)
        withAnimation(Motion.snappy) { self.preview = next < Stage.allCases.endIndex ? Stage.allCases[next] : nil }
    }

    func move(in library: Library) {
        if preview != nil { return advancePreview() }
        library.moveExtensionToNewAddress(id: Self.catalogID)
        withAnimation(Motion.snappy) {
            moved = true
            revision += 1
        }
    }

    func signedIn() {
        if preview != nil { return advancePreview() }
        withAnimation(Motion.snappy) { moved = false }
    }

    func dismiss(_ stage: Stage) {
        if preview != nil { return withAnimation(Motion.snappy) { preview = nil } }
        withAnimation(Motion.snappy) {
            if stage == .done { accepted = false } else { dismissed.insert(stage.rawValue) }
            if stage == .signIn { moved = false }
        }
    }

    private var lastRetry = Date.distantPast

    /// Back in Browsa with the add-browser card up, perhaps from adding Browsa in 1Password: the
    /// extension may not ask the app again for a while, so its connection is started over now (by
    /// reloading extensions), and the app's answer ticks the card. At most every 20 seconds.
    func retryIfWaiting(in library: Library) {
        guard preview == nil, stage(in: library) == .addBrowser, Date().timeIntervalSince(lastRetry) > 20 else { return }
        lastRetry = Date()
        library.reloadExtensions(only: [Self.catalogID])
    }

    func openApp() {
        guard let appURL else { return }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The card, above the sidebar's bottom row. Looks like an announcement. Not shown in private windows.
struct OnePasswordCard: View {
    @Environment(Browser.self) private var browser
    private let setup = OnePasswordSetup.shared
    @State private var anchor = OnePasswordAnchor()

    var body: some View {
        ZStack {
            if !browser.currentSpace.isPrivate, let stage = setup.stage(in: browser.library) {
                card(stage)
                    .id(stage)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.snappy, value: setup.stage(in: browser.library))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setup.retryIfWaiting(in: browser.library)
        }
    }

    private func card(_ stage: Stage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title(stage))
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.trailing, 22)
            Text(message(stage))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if stage == .addBrowser || stage == .done {
                VStack(alignment: .leading, spacing: 5) {
                    step(String(localized: "In 1Password, open Settings › Browser"), done: stage == .done)
                    step(String(localized: "Click Add Browser and choose Browsa"), done: stage == .done)
                }
                .padding(.top, 4)
            }
            if let action = action(stage) {
                HStack {
                    Spacer(minLength: 4)
                    Button(action.title, action: action.run)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .fixedSize()
                        .background { OnePasswordAnchorView(anchor: anchor) }
                }
                .padding(.top, 6)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.06)))
        .clipShape(shape)
        .overlay(alignment: .topTrailing) {
            Button { setup.dismiss(stage) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.mini)
            .padding(6)
            .help("Close")
        }
    }

    typealias Stage = OnePasswordSetup.Stage

    private func title(_ stage: Stage) -> String {
        switch stage {
        case .move: String(localized: "Unlock 1Password with its app")
        case .signIn: String(localized: "Sign in to 1Password once")
        case .addBrowser: String(localized: "Add Browsa to 1Password")
        case .done: String(localized: "1Password is connected")
        }
    }

    private func message(_ stage: Stage) -> String {
        switch stage {
        case .move: String(localized: "1Password's extension needs a quick update in Browsa before the 1Password app can unlock it. You'll sign in to it once afterwards.")
        case .signIn: String(localized: "The extension is updated. Open it and sign in, or unlock it with the 1Password app.")
        case .addBrowser: String(localized: "The 1Password app doesn't know Browsa yet, so the extension can't unlock with it.")
        case .done: String(localized: "The extension now unlocks with the 1Password app.")
        }
    }

    private func action(_ stage: Stage) -> (title: String, run: () -> Void)? {
        switch stage {
        case .move: (String(localized: "Update 1Password"), { setup.move(in: browser.library) })
        case .signIn: (String(localized: "Sign In"), signIn)
        case .addBrowser: (String(localized: "Open 1Password"), {
            setup.openApp()
            // Previewing: stands in for 1Password accepting Browsa a moment later.
            if setup.preview != nil {
                Task { try? await Task.sleep(for: .seconds(3)); setup.advancePreview() }
            }
        })
        case .done: nil
        }
    }

    /// Opens the extension's popup at the button, as its toolbar button would.
    private func signIn() {
        if let ext = browser.library.extensions.first(where: { $0.id == OnePasswordSetup.catalogID }) {
            browser.runExtension(ext, anchor: anchor.view)
        }
        setup.signedIn()
    }

    private func step(_ text: String, done: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 11))
                .foregroundStyle(done ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// On the add sheet and the extension's Library page: what unlocking with the app takes.
struct OnePasswordTip: View {
    private let setup = OnePasswordSetup.shared

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unlock with the 1Password app").font(.system(size: 13, weight: .medium))
                Text("After you add it, open 1Password › Settings › Browser, click Add Browser and choose Browsa. Browsa tells you once it's connected.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if setup.appURL != nil {
                    Button("Open 1Password") { setup.openApp() }
                        // Glass can't be seen on this flat card.
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                        .fixedSize()
                        .padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
    }
}

/// Where the extension's popup opens from the card.
@MainActor final class OnePasswordAnchor {
    weak var view: NSView?
}

private struct OnePasswordAnchorView: NSViewRepresentable {
    let anchor: OnePasswordAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// The one card place above the sidebar's bottom row. A 1Password card comes first, since something
/// isn't working yet; announcements (What's New and the like) wait until it's done, then follow a
/// moment later, so the two never swap places in one go.
struct SidebarCardSlot: View {
    @Environment(Browser.self) private var browser
    @State private var showAnnouncements = true

    var body: some View {
        let onePassword = OnePasswordSetup.shared.stage(in: browser.library) != nil
        ZStack(alignment: .bottom) {
            if onePassword {
                OnePasswordCard()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if showAnnouncements {
                AnnouncementCard()
                    .transition(.opacity)
            }
        }
        .animation(Motion.snappy, value: onePassword)
        .animation(Motion.snappy, value: showAnnouncements)
        .onAppear { showAnnouncements = !onePassword }
        .task(id: onePassword) {
            if onePassword {
                showAnnouncements = false
            } else if !showAnnouncements {
                try? await Task.sleep(for: .seconds(1.5))
                showAnnouncements = true
            }
        }
    }
}
