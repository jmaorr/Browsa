import AppKit
import BrowserCore
import EventKit
import Extensibility
import Suggest
import SwiftUI

/// Today's meetings from the Mac's calendar: a reminder just before one, Join, and its call and documents
/// together in a group of tabs. Off until it's switched on; nothing about the calendar leaves this Mac.
@MainActor @Observable
final class Meetings {
    static let shared = Meetings()

    struct Meeting: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date, end: Date
        let color: Color
        let place: String?
        let call: URL?
        let documents: [URL]
        func isNow(_ now: Date) -> Bool { start <= now && end > now }
    }

    private(set) var today: [Meeting] = []
    private(set) var now = Date.now
    private(set) var isAllowed = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    var wasRefused: Bool { [.denied, .restricted, .writeOnly].contains(EKEventStore.authorizationStatus(for: .event)) }
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var told: Set<String> = []

    var isOn: Bool { isAllowed && library?.workbench.isEnabled("meetings") == true }
    /// The one going on, or starting within half an hour.
    var next: Meeting? { today.first { $0.end > now && $0.start.timeIntervalSince(now) < 1800 } }

    func start(library: Library) {
        self.library = library
        ChatSources.calendar = { [weak self] in self.flatMap { m in m.isOn ? { m.events(days: $0) } : nil } }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func allow() async {
        isAllowed = (try? await store.requestFullAccessToEvents()) ?? false
        refresh()
    }

    func refresh() {
        guard isOn else { if !today.isEmpty { today = [] }; return }
        now = .now
        let day = Calendar.current.startOfDay(for: now)
        let found = meetings(from: day, to: Calendar.current.date(byAdding: .day, value: 1, to: day) ?? now)
        if found != today { today = found }
        for m in today where m.call != nil && !told.contains(m.id) {
            let left = m.start.timeIntervalSince(now)
            guard left > -60, left <= 75 else { continue }
            told.insert(m.id)
            Task { await SiteNotifications.shared.show(meeting: m.id, title: m.title, body: String(localized: "Starts at \(m.start.formatted(date: .omitted, time: .shortened)). Click to join.")) }
        }
    }

    private func found(from: Date, to: Date) -> [EKEvent] {
        store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .filter { !$0.isAllDay && $0.status != .canceled && $0.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined }
            .sorted { $0.startDate < $1.startDate }
    }

    private func meetings(from: Date, to: Date) -> [Meeting] {
        found(from: from, to: to).map { e in
            let links = MeetingLinks.find(in: [e.url?.absoluteString, e.location, e.notes])
            // An event that repeats has one id for all its days.
            return Meeting(id: "\(e.eventIdentifier ?? e.title ?? "")|\(Int(e.startDate.timeIntervalSince1970))", title: e.title ?? String(localized: "Meeting"),
                           start: e.startDate, end: e.endDate, color: Color(nsColor: e.calendar.color),
                           place: e.location.flatMap { $0.isEmpty || $0.hasPrefix("http") ? nil : $0 }, call: links.call, documents: links.documents)
        }
    }

    /// For Chat, once the user said yes.
    func events(days: Int) -> JSONValue {
        guard isOn else { return [] }
        return .array(found(from: .now, to: Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now).prefix(100).map { e in
            ["title": .string(e.title ?? ""), "start": .string(e.startDate.formatted(.iso8601)), "end": .string(e.endDate.formatted(.iso8601)),
             "location": .string(e.location ?? ""), "people": .string((e.attendees ?? []).compactMap(\.name).joined(separator: ", ")),
             "notes": .string(String((e.notes ?? "").prefix(1_000)))]
        })
    }

    func join(_ id: String) {
        guard let m = today.first(where: { $0.id == id }), let window = library?.activeWindow else { return }
        NSApp.activate()
        window.nsWindow?.makeKeyAndOrderFront(nil)
        join(m, in: window)
    }

    /// Opens the call, with its documents beside it in a group named after the meeting. Again: goes back to it.
    func join(_ m: Meeting, in browser: Browser) {
        guard let call = m.call else { return }
        let space = browser.currentSpace.isPrivate ? browser.regularSpaces[0] : browser.currentSpace
        if let open = space.allTabs.first(where: { $0.url?.host() == call.host() && $0.url?.path == call.path }) { browser.select(open); return }
        let tabs = m.documents.reversed().map { browser.newTab(url: $0, in: space, source: .link, select: false) }
        let tab = browser.newTab(url: call, in: space, source: .link)
        if !tabs.isEmpty { _ = space.newTodayFolder(name: m.title, color: nil, symbol: "video", holding: [tab] + tabs.reversed()) }
        browser.library.scheduleSave()
    }
}

/// The next meeting in the sidebar: how long until it starts, and Join.
struct MeetingCard: View {
    @Environment(Browser.self) private var browser
    private var meetings: Meetings { .shared }

    var body: some View {
        if let m = meetings.next {
            HStack(spacing: 8) {
                Capsule().fill(m.color).frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(MeetingCard.when(m, meetings.now)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                if m.call != nil {
                    Button("Join") { meetings.join(m, in: browser) }
                        .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.small)
                }
            }
            .padding(.vertical, 2)
            .help(m.title)
        }
    }

    static func when(_ m: Meetings.Meeting, _ now: Date) -> String {
        let left = Int((m.start.timeIntervalSince(now) / 60).rounded(.up))
        return m.isNow(now) ? String(localized: "Now, until \(m.end.formatted(date: .omitted, time: .shortened))")
            : left < 60 ? String(localized: "In \(max(1, left)) min") : m.start.formatted(date: .omitted, time: .shortened)
    }
}

/// Today's calendar in the right panel.
struct MeetingsPanel: View {
    @Environment(Browser.self) private var browser
    private var meetings: Meetings { .shared }

    var body: some View {
        if !meetings.isAllowed {
            PanelEmptyState(title: String(localized: "Your Meetings, Here"), symbol: "calendar",
                            message: meetings.wasRefused ? String(localized: "Browsa may not see your calendar. You can change that in System Settings › Privacy & Security › Calendars.")
                                : String(localized: "Browsa reminds you just before a call and opens it with its documents. Your calendar stays on this Mac.")) {
                if meetings.wasRefused {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                } else {
                    Button("Allow Calendar") { Task { await meetings.allow() } }
                }
            }
        } else if meetings.today.isEmpty {
            PanelEmptyState(title: String(localized: "Nothing Today"), symbol: "calendar", message: String(localized: "Meetings from the Calendar app show up here.")) { EmptyView() }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    PanelSectionTitle(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    ForEach(meetings.today) { row($0) }
                }
                .padding(12)
            }
        }
    }

    private func row(_ m: Meetings.Meeting) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Capsule().fill(m.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(m.title).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                Text("\(m.start.formatted(date: .omitted, time: .shortened)) – \(m.end.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                if let place = m.place { Text(place).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
                ForEach(m.documents, id: \.self) { d in
                    Button { browser.newTab(url: d, source: .link) } label: {
                        HStack(spacing: 5) { FaviconView(url: d, size: 13); Text(URLNormalizer.displayHost(d)).font(.system(size: 12)) }
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
            if m.call != nil, m.end > meetings.now {
                Button("Join") { meetings.join(m, in: browser) }.buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
        .opacity(m.end < meetings.now ? 0.5 : 1)
    }
}
