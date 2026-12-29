import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// A glance at a pinned web app (mail, calendar, chat, issues): rest the pointer on it and its page shows as it is
/// now, loaded out of sight, without opening the tab. A calendar also shows the next meeting. Off until you turn
/// it on in Settings › Tabs: a card opening over the tiles gets in the way.
@MainActor
enum AppPreview {
    nonisolated static let key = "previewsPinnedApps"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }

    /// Sites worth a glance. Others keep the ordinary tab preview: hovering shouldn't load just any page.
    private static let apps = ["mail.google.com", "calendar.google.com", "chat.google.com", "outlook.office.com", "outlook.office365.com", "outlook.live.com",
                               "outlook.cloud.microsoft", "app.slack.com", "calendar.notion.so", "mail.notion.so", "www.notion.so", "app.notion.com", "linear.app", "github.com", "gitlab.com",
                               "trello.com", "app.asana.com", "app.todoist.com", "www.icloud.com", "mail.proton.me", "calendar.proton.me", "app.fastmail.com",
                               "app.hey.com", "mail.superhuman.com", "news.ycombinator.com", "app.cal.com"]

    static func knows(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased(), url?.scheme == "https" else { return false }
        return apps.contains(host) || host.hasSuffix(".slack.com") || host.hasSuffix(".atlassian.net")
    }

    static func isCalendar(_ url: URL?) -> Bool {
        guard knows(url), let url, let host = url.host()?.lowercased() else { return false }
        return host.hasPrefix("calendar.") || host == "app.cal.com" || url.path.hasPrefix("/calendar")
    }

    private static var kept: [String: (image: NSImage, taken: Date)] = [:]
    private static var loading: [String: Task<NSImage?, Never>] = [:]
    private static func key(_ url: URL, _ profile: BrowsingProfile) -> String { "\(profile)|\(url.absoluteString)" }

    /// The last one taken, however old, to show while a new one loads.
    static func last(_ url: URL, _ profile: BrowsingProfile) -> NSImage? { kept[key(url, profile)]?.image }

    /// The page as it is now; one less than a minute old counts.
    static func image(_ url: URL, profile: BrowsingProfile, engine: any BrowserEngine) async -> NSImage? {
        let id = key(url, profile)
        if let k = kept[id], Date.now.timeIntervalSince(k.taken) < 60 { return k.image }
        if let task = loading[id] { return await task.value }
        let task = Task { await PageReader.picture(of: url, profile: profile, engine: engine) }
        loading[id] = task
        let image = await task.value
        loading[id] = nil
        guard let image else { return nil }
        kept[id] = (image, .now)
        // Pictures of someone's mail don't pile up.
        if kept.count > 8, let oldest = kept.min(by: { $0.value.taken < $1.value.taken })?.key { kept[oldest] = nil }
        return image
    }
}

/// The card for a favourite, which may have no tab.
private struct AppPreviewCard: View {
    @Environment(Browser.self) private var browser
    let url: URL
    let title: String
    @State private var image: NSImage?
    @State private var settled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.primary.opacity(0.06)
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                else if settled { FaviconView(url: url, size: 40, chip: true, letter: title) }
                else { ProgressView().controlSize(.small) }
            }
            .frame(width: 320, height: 225).clipShape(.rect(cornerRadius: 8, style: .continuous))
            Text(verbatim: title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if AppPreview.isCalendar(url) { NextMeetingLine() }
        }
        .frame(width: 320).padding(10)
        .task {
            let profile = browser.library.profile(for: browser.currentSpace)
            image = AppPreview.last(url, profile)
            if let new = await AppPreview.image(url, profile: profile, engine: browser.engine) { image = new }
            settled = true
        }
    }
}

extension View {
    /// The glance at a favourite that's a web app.
    func appPreview(_ url: URL, title: String, browser: Browser, blocked: Bool) -> some View {
        modifier(AppPreviewAnchor(url: url, title: title, browser: browser, blocked: blocked))
    }
}

private struct AppPreviewAnchor: ViewModifier {
    let url: URL
    let title: String
    let browser: Browser
    /// While it's being dragged, or its page is in front already.
    let blocked: Bool
    @State private var shows = false
    @State private var hovering = false
    @State private var onCard = false
    @State private var timer: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                timer?.cancel()
                if inside {
                    guard AppPreview.isOn, AppPreview.knows(url), !browser.currentSpace.isPrivate else { return }
                    timer = Task { try? await Task.sleep(for: .milliseconds(600)); if !Task.isCancelled, hovering, !blocked { shows = true } }
                } else if shows {
                    timer = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled, !hovering, !onCard { shows = false } }
                }
            }
            // A click opens the site: the card has done its job, or must not come up after it.
            .simultaneousGesture(TapGesture().onEnded { timer?.cancel(); shows = false })
            .onChange(of: blocked) { if blocked { timer?.cancel(); shows = false } }
            #if DEBUG
            // Posted events don't count as hovering, so SpikeBrowsa opens the card this way.
            .onReceive(NotificationCenter.default.publisher(for: .init("AppPreviewForceShow"))) { shows = ($0.object as? String) == url.host() }
            #endif
            .popover(isPresented: $shows, arrowEdge: .trailing) {
                AppPreviewCard(url: url, title: title).environment(browser)
                    .onHover { over in onCard = over; if !over, !hovering { shows = false } }
                    .onDisappear { onCard = false }
            }
    }
}
