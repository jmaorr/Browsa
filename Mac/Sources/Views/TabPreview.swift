import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// How long the pointer has to rest on a tab before its preview shows.
private let hoverDelay: Duration = .milliseconds(600)

extension View {
    /// Shows a preview of `tab`'s page when the pointer rests on this view for a moment, if
    /// Settings › Tabs › "Preview a tab on hover" is on. The page is only asked for a
    /// snapshot when it's already loaded: hovering mustn't wake a tab (that would mark it used).
    /// `arrowEdge` is the anchor edge the card hangs from — sidebar rows pass `.trailing`, so the
    /// card opens over the page beside the sidebar rather than on top of the tab list.
    /// `attachmentAnchor` defaults to the whole view; compact rows lower the point to clear their
    /// close badge without moving the card away from the rail.
    func tabHoverPreview(tab: BrowserTab, browser: Browser, arrowEdge: Edge = .bottom,
                         attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds)) -> some View {
        TabPreviewAnchor(content: self, tab: tab, browser: browser, arrowEdge: arrowEdge,
                         attachmentAnchor: attachmentAnchor)
    }
}

/// Wraps a tab row or chip: a hover timer that opens the preview popover anchored to the view.
private struct TabPreviewAnchor<Content: View>: View {
    let content: Content
    let tab: BrowserTab
    let browser: Browser
    let arrowEdge: Edge
    let attachmentAnchor: PopoverAttachmentAnchor
    @State private var hovering = false
    @State private var preview = false
    @State private var onCard = false
    @State private var timer: Task<Void, Never>?
    /// A pinned web app, which gets a glance even with tab previews off.
    private var isPinnedApp: Bool { tab.isPinned && !tab.isPrivate && AppPreview.isOn && AppPreview.knows(tab.url) }

    var body: some View {
        content
            .onHover { inside in
                hovering = inside
                timer?.cancel()
                if inside, browser.tabHoverPreviews || isPinnedApp {
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: hoverDelay)
                        guard !Task.isCancelled, hovering else { return }
                        preview = true
                    }
                } else if !inside, preview {
                    // A moment to get to the card, for its buttons.
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        if !Task.isCancelled, !hovering, !onCard { preview = false }
                    }
                } else {
                    preview = false
                }
            }
            .popover(isPresented: $preview, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
                TabPreviewCard(tab: tab)
                    .environment(browser)
                    .onHover { over in onCard = over; if !over, !hovering { preview = false } }
                    .onDisappear { onCard = false }
            }
            #if DEBUG
            // SpikeBrowsa screenshots can't synthesize a real pointer hover (tracking areas
            // ignore posted events), so DEBUG builds can force the selected tab's preview —
            // same trick as `CompactRowForceHover` in SpaceTabs.swift. Once per launch only:
            // rows reappear on every space swipe, and the card mustn't keep popping up then.
            .onAppear {
                guard UserDefaults.standard.bool(forKey: "TabPreviewForceShow"),
                      !TabPreviewDebug.forcedOnce,
                      browser.selectedTabID(in: browser.currentSpace) == tab.id else { return }
                TabPreviewDebug.forcedOnce = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(800))
                    preview = true
                }
            }
            #endif
    }
}

#if DEBUG
/// The forced preview (`TabPreviewForceShow`) has shown this launch.
@MainActor private enum TabPreviewDebug { static var forcedOnce = false }
#endif

/// Main-actor box for a snapshot in flight, so the card's bounded wait can poll it.
private final class SnapshotBox {
    var image: CGImage?
    var done = false
}

/// A tab's preview: a snapshot of its page when one is available, with the title and address under
/// it. Fresh hover captures expire after a minute; a capture made while a page was visible stays
/// until navigation, with a bounded cache. A tab never captured shows its site icon instead of
/// spinning forever or waking a background page.
struct TabPreviewCard: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    @State private var image: NSImage?
    /// The snapshot attempt has finished, one way or the other; the spinner only shows until then.
    @State private var settled = false

    private struct CacheEntry {
        let url: URL?
        let generation: Int
        let image: NSImage
        let taken: Date
        let keepUntilNavigation: Bool
    }

    /// Keyed by tab and URL so navigation invalidates the old page. Confined to the main actor.
    private static var cache: [UUID: CacheEntry] = [:]
    private static let cacheTTL: TimeInterval = 60
    /// Last-visible images live longer than hover captures, so bound their memory as well.
    private static let maximumCachedPreviews = 20

    @MainActor static func cachedImage(for tab: BrowserTab) -> NSImage? {
        guard let hit = cache[tab.id] else { return nil }
        guard hit.url == tab.url, hit.generation == tab.loadGeneration else {
            cache[tab.id] = nil
            return nil
        }
        // A reload or an error must not keep presenting the previous document's image.
        guard !tab.isLoading, tab.loadError == nil else { return nil }
        if hit.keepUntilNavigation || Date().timeIntervalSince(hit.taken) < cacheTTL {
            return hit.image
        }
        cache[tab.id] = nil
        return nil
    }

    @MainActor static func store(_ image: NSImage, for tab: BrowserTab, keepUntilNavigation: Bool = false) {
        // Once a tab has a last-visible image, later captures of that same document remain useful
        // after the hover TTL. A new URL or load generation must not inherit the old keep flag.
        let previous = cache[tab.id]
        let sameDocument = previous?.url == tab.url && previous?.generation == tab.loadGeneration
        let keep = keepUntilNavigation || (sameDocument && previous?.keepUntilNavigation == true && !tab.isLoading && tab.loadError == nil)
        cache = cache.filter { $0.value.keepUntilNavigation || Date().timeIntervalSince($0.value.taken) < cacheTTL }
        cache[tab.id] = CacheEntry(url: tab.url, generation: tab.loadGeneration, image: image,
                                   taken: .now, keepUntilNavigation: keep)
        if cache.count > maximumCachedPreviews {
            let oldest = cache.sorted { $0.value.taken < $1.value.taken }.map { $0.key }
            for id in oldest.prefix(cache.count - maximumCachedPreviews) { cache[id] = nil }
        }
    }

    /// Captures all of the visible page at the card's width in points, with a bounded wait for WebKit.
    @MainActor static func capture(page: any EnginePage) async -> NSImage? {
        // A rect here would crop in page coordinates; snapshotWidth scales the whole viewport.
        // WebKit applies the display scale itself, so 280 points is still a 2x image on Retina.
        // WebKit can wait forever for an occluded view, so never leave the card spinning.
        let box = SnapshotBox()
        let task = Task { @MainActor in
            box.image = await page.snapshot(snapshotWidth: 280)
            box.done = true
        }
        let deadline = Date().addingTimeInterval(2)
        while !box.done && !Task.isCancelled && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard box.done else { task.cancel(); return nil }
        guard let cg = box.image else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static let maximumThumbnailSize = CGSize(width: 280, height: 175)

    /// Fit the capture inside the old maximum bounds without letterboxing it. In particular, a
    /// tall/narrow page gets a narrower card instead of empty strips on both sides.
    private var thumbnailSize: CGSize {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return Self.maximumThumbnailSize
        }
        let scale = min(Self.maximumThumbnailSize.width / image.size.width,
                        Self.maximumThumbnailSize.height / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    var body: some View {
        let size = thumbnailSize
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else if settled {
                    // No snapshot to show: the tab's own icon on a neutral field.
                    Color.primary.opacity(0.06)
                    TabIcon(tab: tab, size: 44)
                } else {
                    Color.primary.opacity(0.06)
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Color.primary.opacity(0.04))
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.displayTitle.isEmpty ? (tab.url?.host() ?? String(localized: "New Tab")) : tab.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let url = tab.url {
                    Text(url.absoluteString)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(width: size.width, alignment: .leading)
            if tab.media.showsControls {
                HStack(spacing: 6) {
                    MediaButton(symbol: tab.media.isPlaying ? "pause.fill" : "play.fill", help: tab.media.isPlaying ? String(localized: "Pause") : String(localized: "Play"), size: 28) {
                        browser.library.videoPiP.playPause(tab)
                    }
                    if tab.media.hasVideo {
                        MediaButton(symbol: "pip.enter", help: String(localized: "Picture in Picture"), size: 28) { browser.library.videoPiP.toggle(tab) }
                        MediaButton(symbol: "airplay.video", help: String(localized: "Play on a TV"), size: 28) { browser.library.existingController(for: tab)?.page.media(.chooseScreen) }
                    }
                    let muted = browser.library.isMuted(tab)
                    MediaButton(symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", help: muted ? String(localized: "Unmute Site") : String(localized: "Mute Site"), size: 28) {
                        browser.library.setMuted(!muted, siteOf: tab)
                    }
                    Spacer(minLength: 0)
                }
            }
            if tab.isPinned, AppPreview.isCalendar(tab.url) { NextMeetingLine() }
            if let path = PullRequestStatus.path(tab.url) { PullRequestLine(path: path, isPrivate: tab.isPrivate) }
        }
        .frame(width: size.width)
        .padding(10)
        .animation(Motion.snappy, value: size)
        .task { await loadSnapshot() }
    }

    /// Uses a last-visible image for a background tab. A visible tab gets a fresh capture when
    /// hovered, so same-URL SPA updates do not leave its last-visible image stale; neither path
    /// creates a controller or wakes a background tab.
    private func loadSnapshot() async {
        let page = browser.library.existingController(for: tab)?.page
        if let cached = Self.cachedImage(for: tab) {
            image = cached
            settled = true
        }
        guard let page, page.view.window != nil else {
            // A pinned web app is read again out of sight, so the card shows it as it is now.
            if tab.isPinned, !tab.isPrivate, AppPreview.isOn, AppPreview.knows(tab.url), let url = tab.url {
                let profile = browser.library.profile(for: tab)
                if image == nil { image = AppPreview.last(url, profile) }
                if let new = await AppPreview.image(url, profile: profile, engine: browser.engine), tab.url == url { image = new }
            }
            settled = true
            return
        }
        // The visible-page capture below is allowed; a loading or failed page is not a useful
        // last-visible image, and PageCardView will capture it when it settles.
        guard !tab.isLoading, tab.loadError == nil else {
            settled = true
            return
        }
        let url = tab.url
        let generation = tab.loadGeneration
        guard let snapshot = await Self.capture(page: page),
              tab.url == url, tab.loadGeneration == generation, !tab.isLoading, tab.loadError == nil else {
            settled = true
            return
        }
        Self.store(snapshot, for: tab, keepUntilNavigation: true)
        image = snapshot
        settled = true
    }
}

/// A pull request's state, checks and conflicts, under its preview.
private struct PullRequestLine: View {
    let path: String
    let isPrivate: Bool

    var body: some View {
        let s = PullRequestStatus.shared.known[path]
        VStack(alignment: .leading, spacing: 5) {
            if let s {
                HStack(spacing: 10) {
                    Label(s.stateName, systemImage: s.state == "Merged" ? "arrow.triangle.merge" : "arrow.triangle.pull")
                        .foregroundStyle(s.state == "Merged" ? .purple : s.state == "Closed" ? .red : s.state == "Draft" ? .secondary : .green)
                    if s.failed > 0 { Label("\(s.failed) failed", systemImage: "xmark.circle.fill").foregroundStyle(.red) }
                    if s.running > 0 { Label("\(s.running) running", systemImage: "circle.dotted").foregroundStyle(.orange) }
                    if s.passed > 0 { Label("\(s.passed) passed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                if s.hasConflicts { Label("Has conflicts", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.system(size: 11, weight: .medium))
        .task { if !isPrivate { await PullRequestStatus.shared.refresh(path) } }
    }
}
