import SwiftUI
import AppKit
import AVFoundation

// The Library's front page: the featured pack as a hero, filters, and cards whose art is a short
// loop made with the What's New animation kit (website/scripts/whats-new-anim/library). A card
// without a loop yet shows its icon on its colour instead.

// MARK: - Filters

enum LibraryFilter: String, CaseIterable, Hashable {
    case all, plugins, packs, privacy, extensions, on

    /// Packs only gets a tab when there's more than the one at the top of the page.
    @MainActor static var shown: [LibraryFilter] { allCases.filter { $0 != .packs || LibraryCatalog.packs.count > 1 } }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .plugins: String(localized: "Plugins")
        case .packs: String(localized: "Packs")
        case .privacy: String(localized: "Privacy and Performance")
        case .extensions: String(localized: "Extensions")
        case .on: String(localized: "On")
        }
    }
}

// MARK: - Art

/// The loops and their posters, bundled as `library-<id>.mp4` and `library-<id>.jpg`.
enum LibraryArt {
    static func clip(_ id: String) -> URL? { Bundle.main.url(forResource: "library-\(id)", withExtension: "mp4") }
    static func poster(_ id: String) -> NSImage? { Bundle.main.image(forResource: "library-\(id)") }
    static func has(_ id: String) -> Bool { clip(id) != nil || poster(id) != nil }
    /// Width over height: card loops are 2:1, the hero's 16:10.
    static func aspect(_ id: String) -> CGFloat {
        guard let size = poster(id)?.size, size.height > 0 else { return 2 }
        return size.width / size.height
    }

    /// The one wallpaper every clip sits on, for the hero's background.
    static var wallpaper: NSImage? { Bundle.main.image(forResource: "library-wallpaper") }
}

/// A plugin's art, filling its frame: a still that rests until the pointer is on it, then its clip from the start.
/// Off again, it settles back on the still. With Reduce Motion on, or no clip, it stays the still.
struct LibraryArtView: View {
    let id: String
    /// Plays by itself, for places that show one clip at a time (a plugin's page, the demo).
    var plays = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Off screen, a loop pauses, so a long scroll isn't decoding video nobody sees.
    @State private var visible = true
    @State private var hovering = false

    var body: some View {
        // The still sets no size of its own, so a card is the same with and without one.
        Color.clear
            .overlay {
                if let poster = LibraryArt.poster(id) {
                    Image(nsImage: poster).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.secondary.opacity(0.1)
                }
            }
            .overlay {
                // Only there while it plays, so a page of cards at rest holds no video at all.
                if !reduceMotion, plays || hovering, let url = LibraryArt.clip(id) {
                    LoopingPlayer(url: url, playing: visible).transition(.opacity)
                }
            }
            .clipped()
            .contentShape(.rect)
            .onRestingHover { h in if !plays { withAnimation(.easeInOut(duration: 0.3)) { hovering = h } } }
            .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
            #if SPIKE
            // The test harness can't move the real pointer.
            .onReceive(NotificationCenter.default.publisher(for: .init("SpikeHoverArt"))) { n in
                withAnimation(.easeInOut(duration: 0.3)) { hovering = n.object as? String == id }
            }
            #endif
    }
}

struct LoopingPlayer: NSViewRepresentable {
    let url: URL
    var playing = true

    func makeNSView(context: Context) -> PlayerView { PlayerView(loop: LoopPool.loop(for: url)) }
    func updateNSView(_ view: PlayerView, context: Context) { view.wantsToPlay = playing }
    static func dismantleNSView(_ view: PlayerView, coordinator: ()) { view.detach() }

    /// Shows one of the pool's loops. Making a view is just a layer: the player already exists.
    final class PlayerView: NSView {
        private let loop: LoopPool.Loop
        private let playerLayer = AVPlayerLayer()
        private var counted = false

        init(loop: LoopPool.Loop) {
            self.loop = loop
            super.init(frame: .zero)
            wantsLayer = true
            playerLayer.player = loop.player
            playerLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        /// False while scrolled out of sight.
        var wantsToPlay = true { didSet { if wantsToPlay != oldValue { update() } } }

        // Counts as a viewer only while it's in a window and on screen.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        private func update() {
            let watching = window != nil && wantsToPlay
            guard watching != counted else { return }
            counted = watching
            loop.viewers += watching ? 1 : -1
        }

        func detach() {
            if counted { counted = false; loop.viewers -= 1 }
            playerLayer.player = nil
        }
    }
}

/// One player per clip, so cards scrolling in and out (and the hero and its demo sheet) reuse it instead of
/// making a player on the main thread each time. The clip's file is opened off the main thread; a loop plays while
/// at least one view on screen shows it, and lets go of its decoded video ten seconds after the last one goes.
@MainActor
enum LoopPool {
    @MainActor final class Loop {
        let player = AVQueuePlayer()
        private let url: URL
        private var looper: AVPlayerLooper?
        private var loading: Task<Void, Never>?
        private var letGo: Task<Void, Never>?
        var viewers = 0 { didSet { if viewers != oldValue { sync() } } }

        init(url: URL) {
            self.url = url
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
        }

        private func load() {
            guard loading == nil else { return }
            let asset = AVURLAsset(url: url)
            loading = Task { @MainActor [weak self] in
                _ = try? await asset.load(.duration)
                guard let self, !Task.isCancelled else { return }
                self.looper = AVPlayerLooper(player: self.player, templateItem: AVPlayerItem(asset: asset))
                self.sync()
            }
        }

        private func sync() {
            letGo?.cancel()
            guard viewers <= 0 else {
                guard looper != nil else { return load() }
                // Always from the start, just past the fade at its loop point: the still covers the beginning.
                player.seek(to: CMTime(seconds: 0.3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
                return
            }
            player.pause()
            letGo = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                self.loading?.cancel()
                self.loading = nil
                self.looper?.disableLooping()
                self.looper = nil
                self.player.removeAllItems()
            }
        }
    }

    private static var loops: [URL: Loop] = [:]
    static func loop(for url: URL) -> Loop {
        if let loop = loops[url] { return loop }
        let loop = Loop(url: url)
        loops[url] = loop
        return loop
    }
}

/// A plugin's or pack's loop at the top of its page, larger than on its card.
struct DetailArt: View {
    let id: String
    /// Fixed height, for pages whose settings need the room; otherwise it follows the clip's shape.
    var height: CGFloat?

    var body: some View {
        if LibraryArt.has(id) {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            Group {
                if let height {
                    LibraryArtView(id: id, plays: true).frame(height: height).frame(maxWidth: .infinity)
                } else {
                    LibraryArtView(id: id, plays: true).aspectRatio(LibraryArt.aspect(id), contentMode: .fit)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        }
    }
}

// MARK: - Hero

/// The featured pack, with its loop on a soft copy of its own wallpaper.
struct LibraryHero: View {
    @Environment(Browser.self) private var browser
    let pack: PluginPack
    let dismiss: () -> Void
    let open: () -> Void
    @State private var demo = false
    @Environment(\.colorScheme) private var scheme
    private var on: Bool { LibraryActions.isPackOn(pack, in: browser) }

    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                PackFan(pack: pack, size: 30).frame(width: 74, height: 44, alignment: .leading)
                Text(pack.title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(.secondary)
                Text("Build with an agent beside you")
                    .font(.system(size: 30, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                Text(pack.about).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if on {
                        Label("On", systemImage: "checkmark").font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14).frame(height: 30)
                            .glassEffect(.regular, in: .capsule)
                    } else {
                        Button("Turn On \(pack.title)") { LibraryActions.flipPack(pack, on: true, in: browser) }
                            .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                    }
                    Button("Try the Demo", systemImage: "play.fill") { demo = true }
                        .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 340, alignment: .leading)
            Spacer(minLength: 0)
            LibraryArtView(id: pack.id)
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black)
                        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                }
        }
        .padding(.leading, 36).padding(.trailing, 24).padding(.vertical, 24)
        .frame(height: 340)
        .background {
            // The clips' own wallpaper, washed toward the page's colour behind the text, so the text,
            // icons and glass buttons follow light and dark like the rest of the page.
            ZStack {
                if let wall = LibraryArt.wallpaper {
                    Image(nsImage: wall).resizable().aspectRatio(contentMode: .fill)
                } else {
                    PackGlow(pack: pack)
                }
                let base = Color(nsColor: .textBackgroundColor)
                LinearGradient(stops: [.init(color: base.opacity(scheme == .dark ? 0.86 : 0.9), location: 0),
                                       .init(color: base.opacity(scheme == .dark ? 0.6 : 0.55), location: 0.42),
                                       .init(color: base.opacity(0.0), location: 0.75)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 20, y: 10)
        }
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .overlay(alignment: .topTrailing) {
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .padding(10)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .sheet(isPresented: $demo) { LibraryDemoSheet(pack: pack) }
    }
}

/// Try the Demo: the pack's loop, large, with the switch beside it.
private struct LibraryDemoSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let pack: PluginPack
    private var on: Bool { LibraryActions.isPackOn(pack, in: browser) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.title).font(.system(size: 20, weight: .bold))
                    Text(pack.blurb).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 14, height: 14) }
                    .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    .keyboardShortcut(.cancelAction)
            }
            LibraryArtView(id: pack.id, plays: true)
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.1)))
            HStack {
                Text(pack.about).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                if on {
                    Label("On", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                } else {
                    Button("Turn On \(pack.title)") { dismiss(); LibraryActions.flipPack(pack, on: true, in: browser) }
                        .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 820)
    }
}

// MARK: - Cards

/// A plugin with art on top and its name, line and switch below, like a widget.
struct PluginArtCard: View {
    @Environment(Browser.self) private var browser
    let plugin: PluginInfo
    let isFocused: Bool
    let open: () -> Void
    @State private var hovering = false
    private var on: Bool { LibraryActions.isOn(plugin.id, in: browser) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            art
                .frame(height: 140)
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .padding([.top, .horizontal], 6)
            HStack(spacing: 11) {
                PluginIcon(plugin: plugin, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(plugin.title).font(.system(size: 14, weight: .semibold))
                    Text(plugin.blurb).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(plugin.byline).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
                }
                Spacer(minLength: 4)
                LibrarySwitchButton(on: on) { LibraryActions.flip(plugin.id, on: $0, in: browser) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
        }
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.09), lineWidth: 0.5))
        .background {
            // On a plain shape: a shadow on the card itself is worked out from the playing loop every frame.
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(hovering ? 0.16 : 0.07), radius: hovering ? 22 : 12, y: hovering ? 12 : 6)
        }
        .offset(y: hovering ? -2 : 0)
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onRestingHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .modifier(FocusRing(on: isFocused, radius: 20))
    }

    @ViewBuilder private var art: some View {
        if LibraryArt.has(plugin.id) {
            LibraryArtView(id: plugin.id)
        } else {
            // No loop yet: the plugin's colour, and its glyph large.
            ZStack {
                LinearGradient(colors: [plugin.tint.opacity(0.35), plugin.tint.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                PluginIcon(plugin: plugin, size: 72)
            }
        }
    }
}

/// The buttons on the Library's cards: the shape and size of the glass ones, drawn flat. A glass button works out
/// its glass again whenever it moves, and with one or two on every card the page scrolled at about 35 frames a second.
struct CardButtonStyle: ButtonStyle {
    var isProminent = false
    var isCircle = false
    var height: CGFloat = 28
    /// The label's colour, when it's more than plain text.
    var colour: Color?

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: CardButtonStyle
        let configuration: Configuration
        @Environment(\.controlActiveState) private var activeState
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            // Like the system's own, it goes grey in a window behind another.
            let filled = style.isProminent && activeState != .inactive
            configuration.label
                .foregroundStyle(filled ? Color.white : style.colour ?? .primary)
                .padding(.horizontal, style.isCircle ? 0 : 12)
                .frame(minWidth: style.height, minHeight: style.height)
                .background(filled ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(hovering ? 0.14 : 0.08)), in: .capsule)
                .overlay(Capsule().fill(.white.opacity(filled && hovering ? 0.12 : 0)))
                .overlay(Capsule().fill(.black.opacity(configuration.isPressed ? 0.15 : 0)))
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.capsule)
                .onHover { hovering = $0 }
        }
    }
}

/// Turn On, or a quiet On that turns it off on click. Same capsule everywhere, and the same width
/// whatever it says, so the text beside it never re-wraps when you point at it or switch it.
struct LibrarySwitchButton: View {
    let on: Bool
    let set: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        Button { set(!on) } label: {
            ZStack {
                // Not shown: they only hold the widest label's room.
                turnOff.hidden().accessibilityHidden(true)
                turnOn.hidden().accessibilityHidden(true)
                if !on { turnOn } else if hovering { turnOff } else { Label("On", systemImage: "checkmark") }
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .buttonStyle(CardButtonStyle(height: 24, colour: on && !hovering ? .green : nil))
        .fixedSize()
        .onHover { hovering = $0 }
        .help(on ? Text("Turn off") : Text("Turn on"))
    }

    private var turnOff: some View { Label("Turn Off", systemImage: "xmark") }
    private var turnOn: some View { Text("Turn On") }
}

/// The last tile in Extensions: a sunken slot that opens Add Chrome Extension.
struct AddExtensionSlot: View {
    let add: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: add) {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                Text("Add Extension").font(.system(size: 13, weight: .semibold))
                Text("Paste a Chrome Web Store link").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .frame(minHeight: LibraryPage.extensionCardHeight)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(hovering ? 0.07 : 0.05))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.black.opacity(0.12), lineWidth: 2).blur(radius: 2).offset(y: 1.5)
                        .clipShape(.rect(cornerRadius: 14, style: .continuous)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.06)))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
