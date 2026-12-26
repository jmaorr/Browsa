import BrowserCore
import SwiftUI

/// An easel you've made, without opening it: its name, when it last changed, and roughly what's on it.
struct EaselSummary: Identifiable, Sendable {
    let id: UUID, title: String, date: Date
    /// Small, and only the largest things: enough to tell one from another.
    let shapes: [(frame: CGRect, color: Int, kind: EaselItem.Kind)]

    static func all() async -> [EaselSummary] {
        await Task.detached(priority: .userInitiated) {
            let files = (try? FileManager.default.contentsOfDirectory(at: Easel.home, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return files.compactMap { f -> EaselSummary? in
                guard f.pathExtension == "json", let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), let data = try? Data(contentsOf: f), let file = try? JSONDecoder().decode(EaselFile.self, from: data) else { return nil }
                let cards = file.items.filter { $0.kind != .link && $0.kind != .comment }
                // In their own order, so what's on top is on top.
                let large = Set(cards.sorted { $0.w * $0.h > $1.w * $1.h }.prefix(60).map(\.id))
                return EaselSummary(id: id, title: file.title, date: (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast,
                                    shapes: cards.filter { large.contains($0.id) }.map { ($0.frame, $0.color, $0.kind) })
            }
            .sorted { $0.date > $1.date }
        }.value
    }
}

/// Goes up whenever an easel is made, changed or thrown away, so a list of them is read again.
@MainActor @Observable
final class EaselChanges {
    static let shared = EaselChanges()
    private(set) var count = 0
    func note() { count += 1 }
}

/// All your easels, open or closed.
struct EaselShelf: View {
    @Environment(Browser.self) private var browser
    @State private var all: [EaselSummary]?
    @State private var search = ""

    var body: some View {
        let found = (all ?? []).filter { search.isEmpty || $0.title.localizedStandardContains(search) }, current = EaselPage.id(browser.currentTab?.url)
        VStack(alignment: .leading, spacing: 12) {
            if (all?.count ?? 0) > 5 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                    TextField("Search Easels", text: $search).textFieldStyle(.plain).font(.system(size: 13))
                }
                .padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.06), in: .capsule)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 12)], spacing: 12) {
                if search.isEmpty {
                    EaselTile(name: Text("New Easel"), date: nil, isCurrent: false, picture: Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity), delete: nil) { browser.openEasel() }
                }
                ForEach(found) { e in
                    EaselTile(name: e.title.isEmpty ? Text("Untitled Easel") : Text(verbatim: e.title), date: e.date, isCurrent: e.id == current, picture: EaselMiniature(shapes: e.shapes),
                              delete: { withAnimation(Motion.snappy) { if browser.deleteEasel(e.id, title: e.title) { all?.removeAll { $0.id == e.id } } } }) { browser.openEasel(e.id) }
                }
            }
            if !search.isEmpty, found.isEmpty { Text("No easels with that name").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20) }
        }
        .onAppear { EaselCloud.shared.soon() }
        .task(id: EaselChanges.shared.count) {
            // While you're drawing it changes several times a second.
            if all != nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let new = await EaselSummary.all()
            if !Task.isCancelled { withAnimation(Motion.snappy) { all = new } }
        }
    }
}

/// In the sidebar at the right, from any page.
struct EaselShelfPanel: View {
    var body: some View { ScrollView { EaselShelf().padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 16) }.scrollIndicators(.never) }
}

private struct EaselTile<Picture: View>: View {
    let name: Text, date: Date?, isCurrent: Bool, picture: Picture
    let delete: (() -> Void)?
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                picture.frame(height: 88).frame(maxWidth: .infinity)
                    .background(.primary.opacity(hovering ? 0.12 : 0.05), in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.1)), lineWidth: isCurrent ? 2 : 0.5))
                VStack(alignment: .leading, spacing: 1) {
                    name.font(.system(size: 12, weight: .medium)).lineLimit(1)
                    // The same height without one, so every row lines up.
                    Group { if let date { Text(date, format: .relative(presentation: .named)) } else { Text(verbatim: " ") } }.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if let delete {
                PanelIconButton(symbol: "trash", help: String(localized: "Move to Trash"), size: 11, isDestructive: true, action: delete)
                    .background(.regularMaterial, in: .circle).padding(6).opacity(hovering ? 1 : 0)
            }
        }
        .onHover { hovering = $0 }.animation(Motion.quick, value: hovering)
        .contextMenu {
            if let delete {
                Button("Open", systemImage: "arrow.up.forward", action: open)
                Divider()
                Button("Move to Trash", systemImage: "trash", role: .destructive, action: delete)
            }
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct EaselMiniature: View {
    let shapes: [(frame: CGRect, color: Int, kind: EaselItem.Kind)]
    var body: some View {
        Canvas { c, size in
            guard let first = shapes.first?.frame else { return }
            let all = shapes.dropFirst().reduce(first) { $0.union($1.frame) }, room = CGSize(width: size.width - 20, height: size.height - 20)
            let s = min(room.width / max(all.width, 1), room.height / max(all.height, 1), 0.4)
            for x in shapes {
                let r = CGRect(x: size.width / 2 + (x.frame.minX - all.midX) * s, y: size.height / 2 + (x.frame.minY - all.midY) * s, width: max(2, x.frame.width * s), height: max(2, x.frame.height * s))
                switch x.kind {
                case .section, .column: c.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(EaselColor.of(x.color).opacity(0.2)))
                case .text: c.fill(Path(roundedRect: CGRect(x: r.minX, y: r.midY - 1, width: r.width, height: 2), cornerRadius: 1), with: .color(.primary.opacity(0.6)))
                case .note, .shape, .board, .drawing: c.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(EaselColor.of(x.color).opacity(0.8)))
                default: c.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.primary.opacity(0.25)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// On an easel, at the side the list opens.
struct EaselShelfButton: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        let isOn = browser.panel == "easels"
        Button { withAnimation(Motion.dock) { browser.panel = isOn ? nil : "easels" } } label: { Image(systemName: "square.grid.2x2").font(.system(size: 13)).frame(width: 32, height: 32).modifier(BarHover(isOn: isOn)) }
            .buttonStyle(.plain).glassEffect(.regular, in: .circle).help("All Easels").accessibilityLabel(Text("All Easels")).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension Browser {
    /// To the Trash, with an Undo. False when that didn't work, and then nothing has changed.
    @discardableResult func deleteEasel(_ id: UUID, title: String) -> Bool {
        let name = title.isEmpty ? String(localized: "Untitled Easel") : title, wasHere = EaselPage.id(currentTab?.url) == id
        guard let back = Easel.trash(id) else { showToast(String(localized: "Couldn’t move “\(name)” to the Trash")); return false }
        for t in library.allTabs where EaselPage.id(t.url) == id { library.close(t, removingPinned: true) }
        let place = EaselCloud.shared.folder.map { EaselPlace.of($0).name }
        showToast(place.map { String(localized: "“\(name)” is in the Trash, and gone from \($0)") } ?? String(localized: "“\(name)” is in the Trash"),
                  actions: [ToastAction(title: String(localized: "Undo")) { [weak self] in
                      if back() { if wasHere { self?.openEasel(id) } } else { self?.showToast(String(localized: "Couldn’t put it back. It’s still in the Trash")) }
                  }])
        return true
    }
}

extension Easel {
    /// Answers with what puts it back.
    static func trash(_ id: UUID) -> (() -> Bool)? {
        let e = opened(id)
        e?.save()
        var moved: [(from: URL, to: URL)] = []
        for name in [id.uuidString + ".json", id.uuidString, id.uuidString + ".live"] {
            let from = home.appending(path: name)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            var to: NSURL?
            do { try FileManager.default.trashItem(at: from, resultingItemURL: &to) } catch {
                // All of it or nothing.
                for m in moved { try? FileManager.default.moveItem(at: m.to, to: m.from) }
                return nil
            }
            if let to { moved.append((from, to as URL)) }
        }
        forget(id)
        EaselCloud.shared.delete(id)
        EaselChanges.shared.note()
        return {
            var all = !moved.isEmpty
            for m in moved { if (try? FileManager.default.moveItem(at: m.to, to: m.from)) == nil { all = false } }
            remember(id)
            EaselCloud.shared.restore(id)
            EaselChanges.shared.note()
            return all
        }
    }
}

/// In the File menu: the ones used last.
struct EaselMenuItems: View {
    let browser: Browser?
    var body: some View {
        let all = Easel.list()
        ForEach(all.prefix(15), id: \.id) { e in Button { browser?.openEasel(e.id) } label: { Text(verbatim: e.title) } }
        if all.isEmpty { Text("No Easels Yet") }
    }
}
