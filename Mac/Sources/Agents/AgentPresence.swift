import SwiftUI
import BrowserCore
import Suggest

/// Over a page an agent is using: the orb's light rising from the bottom, the agent's own cursor saying what it's doing,
/// and a bar with Take Over and Stop. All of it is drawn over the page, never in it, so the page can't
/// see it and it isn't in the agent's screenshots. Clicks go through to the page, except on the bar.
struct AgentPresenceView: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        let presence = agents.presence[tab.id], hold = agents.holds[tab.id]
        ZStack(alignment: .bottom) {
            if let presence {
                AgentGlowView(colors: SpacePalette.swatch(for: browser.space(containing: tab) ?? browser.currentSpace)).transition(.opacity)
                AgentCursorView(presence: presence, host: tab.url.map(URLNormalizer.displayHost))
                    .transition(.opacity)
            }
            if presence != nil || hold != nil {
                AgentPageBar(tab: tab, presence: presence, hold: hold)
                    .padding(.horizontal, 12).padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// The light behind the agent's bar: the orb's liquid, in the Space's colours like the orb itself.
private struct AgentGlowView: View {
    /// How far up the page it can reach.
    private static let height: CGFloat = 170
    let colors: [Color]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @State private var start = Date()
    @State private var visible = true

    var body: some View {
        let ramp = OrbView.ramp(colors, in: environment)
        GeometryReader { proxy in
            // Keeps moving while another app is in front: that's when you glance over at an agent.
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || !visible)) { context in
                Rectangle().colorEffect(ShaderLibrary.agentGlow(
                    .float2(proxy.size), .float(context.date.timeIntervalSince(start)), .floatArray(ramp)))
            }
        }
        .frame(height: Self.height)
        .background { WindowVisibility { visible = $0 } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Says whether any of the window can be seen, so nothing is drawn for a window that's covered or minimised.
private struct WindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.changed = changed }

    final class Watcher: NSView {
        var changed: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(check), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            // Not while SwiftUI is still updating.
            DispatchQueue.main.async { [weak self] in self?.check() }
        }
        @objc private func check() { if let window { changed?(window.occlusionState.contains(.visible)) } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The agent's cursor: a plain geometric pointer in the agent's own colour, so it's never taken for yours,
/// with a label for what it's doing. It glides to what it's about to use, ripples on a click and outlines a
/// field it types in.
struct AgentCursorView: View {
    /// How long it takes to get somewhere. The step waits for it, so it's kept short.
    static let glide = 0.26

    let presence: AgentBridge.Presence
    let host: String?
    @State private var ripple = false
    @State private var labelSize = CGSize(width: 140, height: 24)
    private var color: Color { AgentIdentity.color(for: presence.caller) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let spot = presence.cursor ?? CGPoint(x: size.width * 0.5, y: size.height * 0.3)
            let at = CGPoint(x: min(max(spot.x, 4), size.width - 20), y: min(max(spot.y, 4), size.height - 24))
            ZStack(alignment: .topLeading) {
                if let field = presence.field {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(color, lineWidth: 2)
                        .background(color.opacity(0.1), in: .rect(cornerRadius: 9, style: .continuous))
                        .frame(width: field.width + 8, height: field.height + 8)
                        .offset(x: field.minX - 4, y: field.minY - 4)
                        .transition(.opacity)
                }
                Circle().strokeBorder(color, lineWidth: 2)
                    .frame(width: 30, height: 30)
                    .scaleEffect(ripple ? 2 : 0.4)
                    .opacity(ripple ? 0 : 0.9)
                    .opacity(presence.clicks > 0 ? 1 : 0)
                    .offset(x: at.x - 15, y: at.y - 15)
                label
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { labelSize = $0 }
                    // Over by the right or bottom edge it goes on the other side of the arrow.
                    .offset(x: at.x + 14 + labelSize.width > size.width - 8 ? at.x - labelSize.width - 4 : at.x + 14,
                            y: at.y + 16 + labelSize.height > size.height - 8 ? at.y - labelSize.height - 2 : at.y + 16)
                ZStack {
                    // White all round, then the colour: seen on any page. The round joins soften its corners.
                    PointerShape().stroke(.white, style: StrokeStyle(lineWidth: 6, lineJoin: .round))
                    PointerShape().stroke(color, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                    PointerShape().fill(color)
                }
                    .frame(width: 17, height: 17)
                    .shadow(color: .black.opacity(0.28), radius: 2.5, y: 1)
                    .offset(x: at.x, y: at.y)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(Motion.reduced ? nil : .smooth(duration: Self.glide), value: at)
            .animation(Motion.snappy, value: presence.field)
        }
        .onChange(of: presence.clicks) {
            ripple = false
            withAnimation(.easeOut(duration: 0.5)) { ripple = true }
        }
        // Over a page, in the page's own coordinates.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var label: some View {
        // Between steps the agent is thinking: say where it is rather than repeat the last thing.
        TimelineView(.periodic(from: presence.at, by: 1)) { context in
            let fresh = context.date.timeIntervalSince(presence.at) < 3
            let words = fresh ? presence.text : host.map { String(localized: "Browsing \($0)") } ?? presence.text
            Text(words)
                .lineLimit(1).truncationMode(.middle)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.opacity)
                .padding(.horizontal, 9).frame(height: 24)
                .frame(maxWidth: 260)
                .background(color.mix(with: .black, by: 0.12), in: .capsule)
                .overlay { Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1.5) }
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                .animation(Motion.snappy, value: words)
        }
    }

    /// A kite: its tip at the top left, notched behind.
    private struct PointerShape: Shape {
        func path(in r: CGRect) -> Path {
            let points: [(CGFloat, CGFloat)] = [(0, 0), (1, 0.36), (0.46, 0.46), (0.36, 1)]
            var p = Path()
            p.addLines(points.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) })
            p.closeSubpath()
            return p
        }
    }
}

/// At the bottom of a page an agent is using: which agent, and Take Over and Stop. Once you've taken over,
/// or the agent has asked for you, it says so and gives the page back.
private struct AgentPageBar: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let presence: AgentBridge.Presence?
    let hold: AgentBridge.Hold?
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        let caller = hold?.caller ?? presence?.caller ?? ""
        let asking = agents.requests.contains { if case .yourTab(let id, _) = $0.grant { id == tab.id } else { false } }
        let name = caller.isEmpty ? String(localized: "The agent") : AgentIdentity.displayName(caller)
        HStack(spacing: 10) {
            WorkingIcon(caller: caller, working: hold == nil)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(hold == nil ? name : hold?.reason == nil ? String(localized: "You have control") : String(localized: "\(name) needs you"))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(hold == nil ? asking ? String(localized: "Waiting for your answer") : String(localized: "Running") : hold?.reason ?? String(localized: "\(name) is keeping off this page"))
                    .font(.system(size: 11)).lineLimit(1)
                    .foregroundStyle(hold == nil ? AnyShapeStyle(AgentLive.bright) : AnyShapeStyle(.white.opacity(0.65)))
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 4) {
                if hold != nil {
                    BarButton(title: hold?.reason == nil ? String(localized: "Give Back") : String(localized: "Done"), help: String(localized: "Let \(name) use this page again")) {
                        withAnimation(Motion.snappy) { agents.giveBack(tab.id) }
                    }
                } else {
                    BarButton(title: String(localized: "Take Over"), help: String(localized: "Use this page yourself. \(name) stops here until you give it back")) {
                        withAnimation(Motion.snappy) { agents.takeOver(tab.id) }
                    }
                    BarButton(title: String(localized: "Stop"), help: String(localized: "Stop all agents"), color: Color(red: 1, green: 0.42, blue: 0.4)) {
                        withAnimation(Motion.snappy) { agents.stopAll(from: browser) }
                    }
                }
            }
            .padding(.leading, 6)
        }
        .foregroundStyle(.white)
        .padding(.leading, 8).padding(.trailing, 8).frame(height: 44)
        // Its own dark fill, not glass: glass loses its tint when Browsa isn't in front, which is just when an
        // agent is likely to be working, and the white text would be lost on a white page.
        .background(Color(red: 0.11, green: 0.085, blue: 0.075).opacity(0.88), in: .rect(cornerRadius: 14, style: .continuous))
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)) }
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.snappy, value: hold)
    }

    private struct BarButton: View {
        let title: String
        let help: String
        var color: Color = .white
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title).font(.system(size: 12, weight: .medium)).fixedSize()
                    .foregroundStyle(color)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(color.opacity(hovering ? 0.2 : 0.09), in: .rect(cornerRadius: 8, style: .continuous))
                    .contentShape(.rect(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            .help(help)
        }
    }

    /// The agent's icon, swelling and shrinking a little while it's at work, and still once it isn't.
    /// Core Animation does it, so it costs Browsa nothing.
    private struct WorkingIcon: View {
        let caller: String
        let working: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Swelling(on: working && !reduceMotion) { AgentIcon(caller: caller, size: 22) }
        }

        private struct Swelling<Content: View>: NSViewRepresentable {
            let on: Bool
            @ViewBuilder let content: Content

            func makeNSView(context: Context) -> Host { Host(rootView: content) }
            func updateNSView(_ view: Host, context: Context) { view.rootView = content; view.on = on }

            final class Host: NSHostingView<Content> {
                var on = false { didSet { if on != oldValue { swell() } } }
                override func layout() { super.layout(); if on, layer?.animation(forKey: "swell") == nil { swell() } }
                override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); swell() }
                private func swell() {
                    wantsLayer = true
                    layer?.removeAnimation(forKey: "swell")
                    guard on, window != nil, bounds.width > 0 else { return }
                    // About its middle, wherever the layer's own anchor is.
                    func scaled(_ s: CGFloat) -> CATransform3D {
                        let x = bounds.width * (0.5 - (layer?.anchorPoint.x ?? 0)), y = bounds.height * (0.5 - (layer?.anchorPoint.y ?? 0))
                        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), s, s, 1), -x, -y, 0)
                    }
                    let a = CABasicAnimation(keyPath: "transform")
                    a.fromValue = scaled(0.96); a.toValue = scaled(1.05)
                    a.duration = 0.8; a.autoreverses = true; a.repeatCount = .infinity
                    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    layer?.add(a, forKey: "swell")
                }
            }
        }
    }
}
