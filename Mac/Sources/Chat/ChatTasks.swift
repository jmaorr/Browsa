import AppKit
import BrowserCore
import ChatKit
import Extensibility
import SwiftUI

/// Something Chat does by itself, once or again and again.
struct ChatTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var prompt: String
    var schedule: ChatSchedule
    var isOn = true
    var last = Date.now
    /// The chat of the last run.
    var chat: UUID?

    init(title: String, prompt: String, schedule: ChatSchedule) { self.title = title; self.prompt = prompt; self.schedule = schedule }

    init?(_ a: JSONValue) {
        guard let title = a["title"]?.string, let prompt = a["prompt"]?.string, let h = a["hour"]?.int, let m = a["minute"]?.int,
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        let schedule: ChatSchedule
        switch a["repeats"]?.string {
        case "daily": schedule = .daily(hour: h, minute: m)
        case "weekly":
            let days = Set((a["weekdays"]?.array ?? []).compactMap(\.int).filter { (1...7).contains($0) })
            guard !days.isEmpty else { return nil }
            schedule = .weekly(days: days, hour: h, minute: m)
        default:
            let parts = (a["date"]?.string ?? "").split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let d = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: h, minute: m)),
                  d > .now else { return nil }
            schedule = .once(d)
        }
        self.init(title: title, prompt: prompt, schedule: schedule)
    }

    var when: String {
        func time(_ h: Int, _ m: Int) -> String {
            (Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now) ?? .now).formatted(date: .omitted, time: .shortened)
        }
        switch schedule {
        case .once(let d): return d.formatted(date: .abbreviated, time: .shortened)
        case .daily(let h, let m): return String(localized: "Every day at \(time(h, m))")
        case .weekly(let days, let h, let m):
            let names = Calendar.current.weekdaySymbols
            return String(localized: "Every \(days.sorted().map { names[$0 - 1] }.formatted(.list(type: .and))) at \(time(h, m))")
        }
    }
}

/// Runs the scheduled tasks while Browsa is open. One missed (the Mac slept, Browsa was closed) runs once,
/// as soon as it can.
@MainActor @Observable
final class ChatTasks {
    static let shared = ChatTasks()
    private(set) var tasks: [ChatTask] = []
    private(set) var running: Set<UUID> = []
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var file: URL { AppFolders.support.appending(path: "chat-tasks.json") }

    func start(library: Library) {
        self.library = library
        if let data = try? Data(contentsOf: file) { tasks = (try? JSONDecoder().decode([ChatTask].self, from: data)) ?? [] }
        loop?.cancel()
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                self?.runDue()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func save(_ task: ChatTask) {
        if let i = tasks.firstIndex(where: { $0.id == task.id }) { tasks[i] = task } else { tasks.append(task) }
        write()
    }
    func remove(_ id: UUID) { tasks.removeAll { $0.id == id }; write() }

    private func write() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(tasks).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func runDue() {
        for t in tasks where t.isOn && !running.contains(t.id) && t.schedule.isDue(at: .now, last: t.last) { run(t) }
    }

    func run(_ task: ChatTask) {
        guard let library, library.workbench.isEnabled("chat"), let browser = library.activeWindow ?? library.windows.first else { return }
        var task = task
        let chat = ChatSession()
        chat.includesPage = false
        task.last = .now
        task.chat = chat.chatID
        if case .once = task.schedule { task.isOn = false }
        save(task)
        running.insert(task.id)
        ChatSession.keep(chat)
        chat.onApproval = { chat, approval in
            Task { await SiteNotifications.shared.show(chat: chat.chatID, title: task.title, body: String(localized: "Needs your OK: \(approval.title)")) }
        }
        chat.onFinish = { [weak self] chat in
            self?.running.remove(task.id)
            chat.onFinish = nil
            let last = chat.exchanges.last
            let words = last?.error?.message ?? String((last?.answer ?? "").prefix(180))
            Task { await SiteNotifications.shared.show(chat: chat.chatID, title: task.title, body: words.isEmpty ? String(localized: "Done") : words) }
        }
        chat.ask(task.prompt, in: browser)
    }
}
