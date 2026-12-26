import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

extension Browser {
    /// Turns a Boost on or off. Open pages on its site change straight away.
    func setBoost(_ style: Boost, on: Bool) {
        if on { library.boosts.insert(style.id) } else { library.boosts.remove(style.id) }
    }

    /// The style to suggest on the current page: one that can run here, is off, and hasn't been suggested
    /// and answered before. Never in private tabs.
    var suggestedBoost: Boost? {
        guard library.workbench.isEnabled("boosts"), let tab = currentTab, !tab.isPrivate, !isReaderShowing else { return nil }
        return Boost.available(for: tab.url).first {
            !library.boosts.contains($0.id) && !library.boostHintsDone.contains($0.id)
        }
    }
}

/// The first time you visit a site that has a Boost, a small glass card offers it. Turning it on, or
/// closing the card, sends the card flying into the puzzle piece in the address bar, which pulses: that's where
/// the style lives from then on. It's suggested once per style.
struct BoostHint: View {
    @Environment(Browser.self) private var browser
    /// Shown after the page has had a moment to settle, rather than the instant the address changes.
    @State private var shown: Boost?
    @State private var flight: CGSize = .zero
    @State private var flying = false
    @State private var cardAnchor = PopupAnchor()
    @State private var appear: Task<Void, Never>?

    var body: some View {
        let suggestion = browser.suggestedBoost
        ZStack(alignment: .topLeading) {
            if let style = shown {
                card(style)
                    .background(HintAnchor(anchor: cardAnchor))
                    .scaleEffect(flying ? 0.06 : 1, anchor: .center)
                    .offset(flight)
                    .opacity(flying ? 0 : 1)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .identity))
            }
        }
        .onChange(of: suggestion?.id, initial: true) { _, id in
            appear?.cancel()
            guard let id else {
                if !flying { withAnimation(Motion.snappy) { shown = nil } }
                return
            }
            appear = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, browser.suggestedBoost?.id == id else { return }
                withAnimation(Motion.spring) { shown = browser.suggestedBoost }
            }
        }
    }

    private func card(_ style: Boost) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "paintbrush.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text("Try a tidier \(style.site)?")
                    .font(.system(size: 13, weight: .semibold))
                Text(style.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 240, alignment: .leading)
            Button("Turn On") { answer(style, turnOn: true) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            Button { answer(style, turnOn: false) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .help("Not now. It stays under the puzzle piece.")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 10)
        // Glass alone lets busy pages show through the text; a material under it keeps it legible.
        .background(.regularMaterial, in: .rect(cornerRadius: 22, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .onExitCommand { answer(style, turnOn: false) }
    }

    /// Either way, the card goes into the puzzle piece so you know where to find the style later.
    private func answer(_ style: Boost, turnOn: Bool) {
        if turnOn { browser.setBoost(style, on: true) }
        browser.library.boostHintsDone.insert(style.id)
        // With the sidebar hidden, slide it out so there's an icon to land on.
        let peeked = !browser.isSidebarDocked && !browser.isSidebarPeeking
        if peeked {
            browser.isSidebarPeekHeld = true
            withAnimation(Motion.peek) { browser.isSidebarPeeking = true }
        }
        Task { @MainActor in
            if peeked { try? await Task.sleep(for: .milliseconds(250)) }
            if !Motion.reduced, let icon = browser.siteIconView, let card = cardAnchor.view, icon.window === card.window {
                // Window coordinates run up from the bottom; SwiftUI offsets run down.
                let to = icon.convert(icon.bounds, to: nil), from = card.convert(card.bounds, to: nil)
                flight = CGSize(width: to.midX - from.midX, height: from.midY - to.midY)
            }
            withAnimation(Motion.reduced ? .easeOut(duration: 0.2) : .smooth(duration: 0.5)) { flying = true }
            try? await Task.sleep(for: .milliseconds(Motion.reduced ? 200 : 420))
            browser.siteIconPulse += 1
            browser.showToast(turnOn
                ? String(localized: "\(style.site) \(style.name) is on. Turn it off under the puzzle piece.")
                : String(localized: "You can turn on \(style.name) under the puzzle piece."))
            try? await Task.sleep(for: .milliseconds(200))
            shown = nil
            flying = false
            flight = .zero
            if peeked {
                try? await Task.sleep(for: .seconds(1.4))
                // Let go of it. It slides back by itself unless the pointer is over it by now.
                browser.isSidebarPeekHeld = false
            }
        }
    }
}

private struct HintAnchor: NSViewRepresentable {
    let anchor: PopupAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}
