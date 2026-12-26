import SwiftUI
import BrowserCore

/// A conversation kept on this Mac.
struct ChatRecord: Codable, Identifiable, Sendable {
    let id: UUID
    var updated: Date
    var exchanges: [ChatExchange]

    var title: String { exchanges.first?.question.replacing("\n", with: " ") ?? String(localized: "Chat") }
    /// What it was about: the pages and documents, once each.
    var about: String {
        var seen: [String] = []
        for name in exchanges.flatMap({ [$0.pageTitle].compactMap(\.self) + $0.documentNames }) where !seen.contains(name) { seen.append(name) }
        return seen.joined(separator: ", ")
    }
}

/// The chats of every window, one small file each in Browsa's own folder, readable only by the user. They
/// aren't synced. What's asked in a private tab never gets here, and neither does a document's text: only its
/// name and what the AI answered.
@MainActor @Observable
final class ChatHistory {
    static let shared = ChatHistory()
    /// Newest first.
    private(set) var records: [ChatRecord] = []
    @ObservationIgnored private var deleted: Set<UUID> = []

    /// One at a time and in order, so a delete can't be overtaken by a save.
    private nonisolated static let disk = DispatchQueue(label: "browsa.chats", qos: .utility)
    private nonisolated static var folder: URL { AppFolders.support.appending(path: "Chats", directoryHint: .isDirectory) }
    private nonisolated static func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".json") }

    private init() {
        Self.disk.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
            let found = files.filter { $0.pathExtension == "json" }
                .compactMap { try? JSONDecoder().decode(ChatRecord.self, from: Data(contentsOf: $0)) }
            Task { @MainActor in
                let here = Set(self.records.map(\.id)).union(self.deleted)
                self.records = (self.records + found.filter { !here.contains($0.id) }).sorted { $0.updated > $1.updated }
            }
        }
    }

    func save(_ record: ChatRecord) {
        deleted.remove(record.id)
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort { $0.updated > $1.updated }
        Self.disk.async {
            let files = FileManager.default
            try? files.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard let data = try? JSONEncoder().encode(record) else { return }
            let file = Self.file(record.id)
            try? data.write(to: file, options: .atomic)
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Exchanges with all the words, newest first.
    func search(_ query: String) -> [(record: ChatRecord, exchange: ChatExchange)] {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty else { return [] }
        return records.flatMap { r in r.exchanges.map { (r, $0) } }.filter { _, e in
            let text = (e.question + " " + e.answer + " " + (e.pageTitle ?? "")).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func delete(_ id: UUID) {
        deleted.insert(id)
        records.removeAll { $0.id == id }
        ChatSession.forget(id)
        Self.disk.async { try? FileManager.default.removeItem(at: Self.file(id)) }
    }

    func deleteAll() {
        // Everything in the folder, also what hasn't been read yet.
        deleted.formUnion(records.map(\.id))
        for r in records { ChatSession.forget(r.id) }
        records = []
        Self.disk.sync {
            for f in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
            where f.pathExtension == "json" { try? FileManager.default.removeItem(at: f) }
        }
    }
}

/// The list of earlier chats: in place of the conversation in the panel, beside it in a tab.
struct ChatHistoryList: View {
    @Environment(Browser.self) private var browser
    let session: ChatSession
    /// Beside the chat: only titles, as the days are above them.
    var isSidebar = false
    let open: (ChatRecord) -> Void
    @State private var confirmsAll = false
    private var history: ChatHistory { .shared }

    var body: some View {
        if history.records.isEmpty {
            PanelEmptyState(title: String(localized: "No Earlier Chats"), symbol: "clock.arrow.circlepath",
                            message: String(localized: "Your chats are kept here, on this Mac only. What you ask in a private tab isn’t kept."))
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(groups, id: \.title) { group in
                            PanelSectionTitle(group.title).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                            ForEach(group.records) { r in
                                ChatHistoryRow(record: r, isOpen: r.id == session.chatID, isShort: isSidebar) { open(r) } delete: { delete(r) }
                            }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 10)
                }
                Divider().opacity(0.5)
                HStack {
                    Text(isSidebar ? String(localized: "On this Mac only") : history.records.count == 1 ? String(localized: "1 chat, on this Mac only") : String(localized: "\(history.records.count) chats, on this Mac only"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Delete All…") { confirmsAll = true }.buttonStyle(.plain)
                }
                .font(.caption)
                .padding(.horizontal, 12).frame(height: 34)
            }
            .confirmationDialog("Delete all chats?", isPresented: $confirmsAll) {
                Button("Delete All Chats", role: .destructive) { withAnimation(Motion.snappy) { history.deleteAll() } }
            } message: {
                Text("This can’t be undone.")
            }
        }
    }

    private func delete(_ r: ChatRecord) {
        withAnimation(Motion.snappy) { history.delete(r.id) }
        browser.showToast(String(localized: "Chat deleted"), actions: [ToastAction(title: String(localized: "Undo")) { withAnimation(Motion.snappy) { history.save(r) } }])
    }

    private var groups: [(title: String, records: [ChatRecord])] {
        let calendar = Calendar.current
        let week = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: .now)) ?? .now
        var out: [(title: String, records: [ChatRecord])] = []
        for r in history.records {
            let title = calendar.isDateInToday(r.updated) ? String(localized: "Today") : calendar.isDateInYesterday(r.updated) ? String(localized: "Yesterday")
                : r.updated > week ? String(localized: "Last 7 Days") : String(localized: "Earlier")
            if out.last?.title == title { out[out.count - 1].records.append(r) } else { out.append((title, [r])) }
        }
        return out
    }
}

private struct ChatHistoryRow: View {
    let record: ChatRecord
    let isOpen: Bool
    var isShort = false
    let open: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).font(.system(size: 13)).lineLimit(1)
                if !isShort { HStack(spacing: 4) {
                    Text(when)
                    if !record.about.isEmpty { Text("·"); Text(record.about).truncationMode(.middle) }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8).padding(.trailing, hovering || !isShort ? 34 : 8).padding(.vertical, isShort ? 7 : 6)
            .background(.primary.opacity(isOpen ? 0.1 : hovering ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            PanelIconButton(symbol: "trash", help: String(localized: "Delete Chat"), size: 11, isDestructive: true, action: delete)
                .padding(.trailing, 6).opacity(hovering ? 1 : 0)
        }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu {
            Group {
                Button("Open", systemImage: "bubble.left", action: open)
                Button("Delete", systemImage: "trash", role: .destructive, action: delete)
            }
            .labelStyle(.titleAndIcon)
        }
        .help(isShort ? record.title : "")
        .accessibilityAction(named: "Delete", delete)
    }

    private var when: String {
        Calendar.current.isDateInToday(record.updated) ? record.updated.formatted(date: .omitted, time: .shortened)
            : record.updated.formatted(.dateTime.day().month(.abbreviated))
    }
}
