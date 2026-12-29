import AppKit
import BrowserCore
import Suggest
import SwiftUI

/// Sharing a Space, a folder or some tabs as a link, and adding one someone shared (`SharedCollection`).
struct CollectionSheet: Identifiable {
    enum Purpose { case share, add }
    let id = UUID()
    let purpose: Purpose
    let collection: SharedCollection
}

extension Browser {
    private func item(_ tab: BrowserTab) -> SharedCollection.Item? {
        guard !tab.isPrivate, let url = tab.url, !LocalSites.isLocal(url) else { return nil }
        return .init(title: tab.displayTitle, url: url)
    }

    private func items(_ nodes: [PinnedNode], in space: Space) -> [SharedCollection.Item] {
        let tabs = Dictionary(space.allTabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return nodes.compactMap { node in
            switch node {
            case .tab(let id): tabs[id].flatMap(item)
            case .folder(let f): .init(folder: f.name, children: items(f.children, in: space))
            }
        }
    }

    func share(_ tabs: [BrowserTab], name: String) { present(SharedCollection(name: name, items: tabs.compactMap(item))) }

    func share(folder: PinnedFolder, in space: Space) {
        let today = space.today.filter { $0.todayFolderID == folder.id }
        present(SharedCollection(name: folder.name, items: today.isEmpty ? items(folder.children, in: space) : today.compactMap(item)))
    }

    func share(space: Space) {
        guard !space.isPrivate else { return }
        var all = items(space.pinnedTree, in: space)
        let listed = space.listedToday
        for f in space.todayFolders { all.append(.init(folder: f.name, children: listed.filter { $0.todayFolderID == f.id }.compactMap(item))) }
        all += listed.filter { $0.todayFolderID == nil }.compactMap(item)
        present(SharedCollection(name: space.name, items: all))
    }

    private func present(_ collection: SharedCollection) {
        let clean = collection.cleaned()
        guard clean.count > 0 else { showToast(String(localized: "There are no web pages here to share")); return }
        guard clean.link() != nil else { showToast(String(localized: "That’s too much for one link")); return }
        collectionSheet = CollectionSheet(purpose: .share, collection: clean)
    }

    /// True when the address is a shared collection: Browsa offers to add it instead of opening the page.
    func openSharedCollection(_ url: URL) -> Bool {
        guard let c = SharedCollection(link: url) else { return false }
        commandBar = nil
        collectionSheet = CollectionSheet(purpose: .add, collection: c)
        return true
    }

    /// In a folder, or a Space of its own. The tabs are listed without loading.
    func add(_ c: SharedCollection, asSpace: Bool) {
        let name = c.n.isEmpty ? String(localized: "Shared Collection") : c.n
        if asSpace { addSpace(); currentSpace.name = name }
        let space = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        func put(_ items: [SharedCollection.Item], in parent: UUID?) {
            for item in items {
                if let url = item.url {
                    let tab = library.insertTab(url: nil, in: space, for: self)
                    tab.url = url
                    tab.title = item.t
                    library.pin(tab, in: space, at: PinnedPlace(parent: parent, index: .max))
                } else if let id = library.newPinnedFolder(in: space, at: PinnedPlace(parent: parent, index: .max), name: item.t) {
                    put(item.c ?? [], in: id)
                }
            }
        }
        if asSpace { put(c.i, in: nil) }
        else if let id = library.newPinnedFolder(in: space, at: PinnedPlace(parent: nil, index: .max), name: name) { put(c.i, in: id) }
        scheduleSave()
        showToast(String(localized: "Added “\(name)” to the sidebar"))
    }
}

struct CollectionSheetView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let sheet: CollectionSheet
    @State private var name: String

    init(sheet: CollectionSheet) {
        self.sheet = sheet
        _name = State(initialValue: sheet.collection.n)
    }

    var body: some View {
        let c = sheet.collection
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                if sheet.purpose == .share {
                    TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 17, weight: .semibold))
                } else {
                    Text(verbatim: c.n.isEmpty ? String(localized: "Shared Collection") : c.n).font(.system(size: 17, weight: .semibold))
                }
                Text("\(c.count) pages").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { CollectionRows(items: c.i, depth: 0) }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            .frame(height: min(300, CGFloat(rows(c.i)) * 28 + 12))
            .background(.primary.opacity(0.04), in: .rect(cornerRadius: 10, style: .continuous))
            if sheet.purpose == .share {
                Text("Anyone with the link can see these addresses. They’re in the link itself, not on a server, so a link you’ve sent can’t be taken back.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if sheet.purpose == .share {
                    Button("Copy Link") {
                        var named = c; named.n = name.trimmingCharacters(in: .whitespaces)
                        guard let link = named.link() else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        dismiss()
                        browser.showToast(String(localized: "Link copied"))
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("New Space") { browser.add(c, asSpace: true); dismiss() }
                    Button("Add to Sidebar") { browser.add(c, asSpace: false); dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20).frame(width: 400)
    }

    private func rows(_ items: [SharedCollection.Item]) -> Int { items.reduce(0) { $0 + 1 + rows($1.c ?? []) } }
}

private struct CollectionRows: View {
    let items: [SharedCollection.Item]
    let depth: Int
    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            HStack(spacing: 8) {
                if let url = item.url { FaviconView(url: url, size: 14, letter: item.t).frame(width: 16) }
                else { Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16) }
                Text(verbatim: item.t).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 8)
                if let url = item.url { Text(verbatim: URLNormalizer.displayHost(url)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1) }
            }
            .padding(.leading, CGFloat(depth) * 16).padding(.horizontal, 6).frame(height: 28)
            if let inside = item.c { AnyView(CollectionRows(items: inside, depth: depth + 1)) }
        }
    }
}
