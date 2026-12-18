import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// How long the pointer has to rest on a tab before its preview shows.
private let hoverDelay: Duration = .milliseconds(350)

extension View {
    /// Shows a preview of `tab`'s page when the pointer rests on this view for a moment, if
    /// Settings › Tabs & Windows › "Preview a tab on hover" is on. The page is only asked for a
    /// snapshot when it's already loaded: hovering mustn't wake a tab (that would mark it used).
    /// `arrowEdge` is the anchor edge the card hangs from — sidebar rows pass `.trailing`, so the
    /// card opens over the page beside the sidebar rather than on top of the tab list.
    func tabHoverPreview(tab: BrowserTab, browser: Browser, arrowEdge: Edge = .bottom) -> some View {
        TabPreviewAnchor(content: self, tab: tab, browser: browser, arrowEdge: arrowEdge)
    }
}

/// Wraps a tab row or chip: a hover timer that opens the preview popover anchored to the view.
private struct TabPreviewAnchor<Content: View>: View {
    let content: Content
    let tab: BrowserTab
    let browser: Browser
    let arrowEdge: Edge
    @State private var hovering = false
    @State private var preview = false
    @State private var timer: Task<Void, Never>?

    var body: some View {
        content
            .onHover { inside in
                hovering = inside
                timer?.cancel()
                if inside, browser.tabHoverPreviews {
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: hoverDelay)
                        guard !Task.isCancelled, hovering else { return }
                        preview = true
                    }
                } else {
                    preview = false
                }
            }
            .popover(isPresented: $preview, arrowEdge: arrowEdge) {
                TabPreviewCard(tab: tab)
                    .environment(browser)
            }
            #if DEBUG
            // SpikeBrowsa screenshots can't synthesize a real pointer hover (tracking areas
            // ignore posted events), so DEBUG builds can force the selected tab's preview —
            // same trick as `CompactRowForceHover` in SpaceTabs.swift.
            .onAppear {
                guard UserDefaults.standard.bool(forKey: "TabPreviewForceShow"),
                      browser.selectedTabID(in: browser.currentSpace) == tab.id else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(800))
                    preview = true
                }
            }
            #endif
    }
}

/// Main-actor box for a snapshot in flight, so the card's bounded wait can poll it.
private final class SnapshotBox {
    var image: CGImage?
    var done = false
}

/// A tab's preview: a snapshot of its page when one is available, with the title and address under
/// it. Snapshots are cached per tab for a minute, so re-hovering a tab shows its page at once; a
/// tab whose page can't be snapshotted (not loaded, or its web view isn't in a window) shows its
/// site icon rather than spinning forever.
struct TabPreviewCard: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    @State private var image: NSImage?
    /// The snapshot attempt has finished, one way or the other; the spinner only shows until then.
    @State private var settled = false

    /// Recently taken snapshots by tab id, keyed with the URL they were taken at so a navigation
    /// invalidates them. Confined to the main actor, like everything that touches these images.
    private static var cache: [UUID: (url: URL?, image: NSImage, taken: Date)] = [:]
    private static let cacheTTL: TimeInterval = 60

    var body: some View {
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
            .frame(width: 320, height: 200)
            .background(Color.primary.opacity(0.04))
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.displayTitle.isEmpty ? (tab.url?.host() ?? "New Tab") : tab.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let url = tab.url {
                    Text(url.absoluteString)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .frame(width: 340)
        .task { await loadSnapshot() }
    }

    /// The page's own snapshot, when the tab is loaded and its web view can be captured. A tab that
    /// isn't loaded shows just its icon, title and address: taking a snapshot would load the page,
    /// which hovering must not do.
    private func loadSnapshot() async {
        // A fresh cached snapshot shows at once, with no spinner at all.
        if let hit = Self.cache[tab.id], hit.url == tab.url,
           Date().timeIntervalSince(hit.taken) < Self.cacheTTL {
            image = hit.image
            settled = true
            return
        }
        defer { settled = true }
        guard let page = browser.library.existingController(for: tab)?.page else { return }
        // A bounded rect: the card shows 320×200 pt, so a 640×400 pt capture is plenty, and a
        // smaller capture comes back sooner than a full-page one.
        let rect = CGRect(x: 0, y: 0, width: 640, height: 400)
        // WebKit's takeSnapshot can wait indefinitely for a paint that never comes — an
        // occluded or hidden web view never produces one — which left the card spinning
        // forever. Poll a bounded wait on a box instead, so the card always settles on the
        // icon placeholder when the page can't be captured in time.
        let box = SnapshotBox()
        let task = Task { @MainActor in
            box.image = await page.snapshot(rect: rect)
            box.done = true
        }
        let deadline = Date().addingTimeInterval(2)
        while !box.done && !Task.isCancelled && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard box.done else { task.cancel(); return }
        guard let cg = box.image else { return }
        let snapshot = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        // Drop expired entries so the cache stays bounded by the tabs hovered lately.
        Self.cache = Self.cache.filter { Date().timeIntervalSince($0.value.taken) < Self.cacheTTL }
        Self.cache[tab.id] = (tab.url, snapshot, .now)
        image = snapshot
    }
}
