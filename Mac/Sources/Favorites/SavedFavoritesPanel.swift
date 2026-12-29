import BrowserCore
import Suggest
import SwiftUI

/// More Favourites, beside the page: search, tags, folders, and the ones in no folder under them.
struct SavedFavoritesPanel: View {
    @Environment(Browser.self) private var browser
    @State private var search = ""
    @State private var tag: String?
    @State private var renaming: UUID?
    @FocusState private var searching: Bool
    private var store: SavedFavorites { .shared }
    private var isFiltering: Bool { tag != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty }
    /// The page in front, if it could be added.
    private var canAdd: Bool {
        guard let tab = browser.currentTab, let url = tab.url, !tab.isPrivate else { return false }
        return url.scheme?.hasPrefix("http") == true && !store.contains(url)
    }

    var body: some View {
        Group {
            if store.items.isEmpty, store.folders.isEmpty {
                PanelEmptyState(title: String(localized: "No Favourites Here Yet"), symbol: "star",
                                message: String(localized: "Keep sites here that you like but don’t need in the sidebar.")) {
                    if canAdd { Button("Add This Page") { browser.keepForLater() } }
                }
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A link or an address dragged here from a page.
        .dropDestination(for: URL.self) { urls, _ in
            let web = urls.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
            for url in web { store.add(url, title: "") }
            return !web.isEmpty
        }
        .panelTitleButtons {
            PanelIconButton(symbol: "folder.badge.plus", help: String(localized: "New Folder"), size: 12) {
                withAnimation(Motion.snappy) { renaming = store.addFolder() }
            }
            PanelIconButton(symbol: "plus", help: String(localized: "Add This Page"), size: 12) { browser.keepForLater() }
                .disabled(!canAdd)
        }
    }

    private var list: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                TextField("Search", text: $search).textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
                    .onSubmit { if let first = store.matching(search, tag: tag).first { browser.open(first) } }
                if !search.isEmpty { PanelIconButton(symbol: "xmark", help: String(localized: "Clear"), box: 18) { search = "" } }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .panelField(focused: searching, cornerRadius: 9)
            .padding(.horizontal, 12)
            if !store.tags.isEmpty { tags }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if isFiltering {
                        let found = store.matching(search, tag: tag)
                        ForEach(found) { row($0) }
                        if found.isEmpty { Text("Nothing Found").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24) }
                    } else {
                        ForEach(store.folders) { folder in
                            SavedFolderRow(folder: folder, count: store.items(in: folder.id).count, renaming: $renaming)
                            if folder.isOpen { ForEach(store.items(in: folder.id)) { row($0).padding(.leading, 18) } }
                        }
                        ForEach(store.items(in: nil)) { row($0) }
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
        .padding(.top, 4)
        .onChange(of: store.tags) { if let tag, !store.tags.contains(tag) { self.tag = nil } }
    }

    private var tags: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(store.tags, id: \.self) { t in
                    SavedTagButton(tag: t, isOn: tag == t) { withAnimation(Motion.snappy) { tag = tag == t ? nil : t } }
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.never)
    }

    private func row(_ f: SavedFavorite) -> some View { SavedFavoriteRow(favorite: f, renaming: $renaming) }
}

/// The outline of a paper tag: a point on the left, round everywhere.
private struct TagShape: InsettableShape {
    var inset: CGFloat = 0
    func inset(by amount: CGFloat) -> TagShape { var s = self; s.inset += amount; return s }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset), tip = r.height * 0.42, soft = min(5, r.height * 0.28)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + tip + soft, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: soft)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX + tip, y: r.maxY), radius: soft)
        p.addArc(tangent1End: CGPoint(x: r.minX + tip, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.midY), radius: soft)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.midY), tangent2End: CGPoint(x: r.minX + tip, y: r.minY), radius: soft * 0.7)
        p.addArc(tangent1End: CGPoint(x: r.minX + tip, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: soft)
        p.closeSubpath()
        return p
    }
}

/// A tag, with its icon and colour if it was given them; otherwise the hole a paper one has.
struct SavedTag: View {
    let tag: String
    var isOn = false
    var isLit = false
    var isSmall = false

    var body: some View {
        let look = SavedFavorites.shared.tagLooks[tag], tint = look?.tint, height: CGFloat = isSmall ? 18 : 22
        HStack(spacing: isSmall ? 4 : 5) {
            if let symbol = look?.symbol {
                Image(systemName: symbol).font(.system(size: isSmall ? 8.5 : 10, weight: .semibold))
            } else {
                Circle().fill(.primary.opacity(isOn ? 0.75 : 0.4)).frame(width: 4, height: 4)
            }
            Text(verbatim: tag).font(.system(size: isSmall ? 10.5 : 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(tint.map { AnyShapeStyle($0.mix(with: .primary, by: isOn ? 0.75 : 0.45)) } ?? AnyShapeStyle(isOn ? .primary : .secondary))
        .padding(.leading, height * 0.42 + (look?.symbol == nil ? 1 : 0)).padding(.trailing, isSmall ? 7 : 9)
        .frame(height: height)
        .background((tint ?? .primary).opacity((tint == nil ? 0.09 : 0.24) + (isOn ? 0.2 : isLit ? 0.08 : 0)), in: TagShape())
        .overlay { TagShape().strokeBorder((tint ?? .primary).opacity(isOn ? 0.5 : 0.14), lineWidth: 0.75) }
        .contentShape(TagShape())
    }
}

/// A tag above the list: click to see only its sites, right-click for its look.
private struct SavedTagButton: View {
    let tag: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var customising = false
    private var store: SavedFavorites { .shared }

    var body: some View {
        Button(action: action) { SavedTag(tag: tag, isOn: isOn, isLit: hovering) }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(Text(verbatim: tag)).accessibilityAddTraits(isOn ? .isSelected : [])
            .contextMenu { Button("Colour and Icon", systemImage: "paintpalette") { customising = true } }
            .popover(isPresented: $customising, arrowEdge: .bottom) {
                let look = store.tagLooks[tag]
                LookPicker(symbol: look?.symbol, color: look?.color, plain: "tag") { c in
                    withAnimation(Motion.snappy) { store.changeTag(tag) { $0.color = c } }
                } setSymbol: { s in
                    withAnimation(Motion.snappy) { store.changeTag(tag) { $0.symbol = s } }
                }
                .popoverBacking()
            }
    }
}

private struct SavedFolderRow: View {
    let folder: SavedFavoriteFolder
    let count: Int
    @Binding var renaming: UUID?
    @State private var name = ""
    @State private var hovering = false
    @State private var isTarget = false
    @State private var customising = false
    @State private var onIcon = false
    @FocusState private var typing: Bool
    private var store: SavedFavorites { .shared }

    var body: some View {
        HStack(spacing: 8) {
            Button { customising = true } label: {
                Image(systemName: folder.symbol ?? (folder.isOpen ? "folder.fill" : "folder")).font(.system(size: 13))
                    .foregroundStyle(folder.tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(onIcon ? 0.12 : 0), in: .rect(cornerRadius: 6, style: .continuous)).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.horizontal, -2)
            .onHover { onIcon = $0 }
            .help("Colour and Icon").accessibilityLabel(Text("Colour and Icon"))
            .popover(isPresented: $customising, arrowEdge: .leading) {
                LookPicker(symbol: folder.symbol, color: folder.color, plain: "folder") { c in
                    withAnimation(Motion.snappy) { store.changeFolder(folder.id) { $0.color = c } }
                } setSymbol: { s in
                    withAnimation(Motion.snappy) { store.changeFolder(folder.id) { $0.symbol = s } }
                }
                .popoverBacking()
            }
            if renaming == folder.id {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 13, weight: .medium)).focused($typing)
                    .onSubmit(finish).onExitCommand { renaming = nil }
                    .onAppear { name = folder.name; typing = true }
                    .onChange(of: typing) { if !typing { finish() } }
            } else {
                Text(verbatim: folder.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(count.formatted()).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(folder.isOpen ? 90 : 0))
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(.primary.opacity(isTarget ? 0.14 : hovering ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { withAnimation(Motion.snappy) { store.changeFolder(folder.id) { $0.isOpen.toggle() } } }
        .onHover { hovering = $0 }
        .dropDestination(for: String.self) { ids, _ in
            let found = ids.compactMap(UUID.init(uuidString:)).filter { id in store.items.contains { $0.id == id } }
            withAnimation(Motion.snappy) { for id in found { store.change(id) { $0.folderID = folder.id } } }
            return !found.isEmpty
        } isTargeted: { isTarget = $0 }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { renaming = folder.id }
            Button("Colour and Icon", systemImage: "paintpalette") { customising = true }
            Button("Remove Folder", systemImage: "folder.badge.minus") { withAnimation(Motion.snappy) { store.removeFolder(folder.id) } }
                .help("What’s in it stays")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func finish() {
        guard renaming == folder.id else { return }
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !new.isEmpty { store.changeFolder(folder.id) { $0.name = new } }
        renaming = nil
    }
}

private struct SavedFavoriteRow: View {
    @Environment(Browser.self) private var browser
    let favorite: SavedFavorite
    @Binding var renaming: UUID?
    @State private var hovering = false
    private var store: SavedFavorites { .shared }

    var body: some View {
        HStack(spacing: 8) {
            FaviconView(url: favorite.url, size: 16, letter: favorite.title).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: favorite.title).font(.system(size: 13)).lineLimit(1)
                if !favorite.note.isEmpty { Text(verbatim: favorite.note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            // Both are always laid out and only one shows, so pointing at a row never changes its size.
            let showsEdit = hovering || store.editing == favorite.id
            ZStack(alignment: .trailing) {
                if let first = favorite.tags.first {
                    HStack(spacing: 4) {
                        SavedTag(tag: first, isSmall: true)
                        if favorite.tags.count > 1 { Text(verbatim: "+\(favorite.tags.count - 1)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: 120, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                        .opacity(showsEdit ? 0 : 1)
                }
                PanelIconButton(symbol: "ellipsis", help: String(localized: "Edit"), size: 12, box: 20) { store.editing = favorite.id }
                    .opacity(showsEdit ? 1 : 0).allowsHitTesting(showsEdit)
            }
            .frame(height: 20)
        }
        .padding(.horizontal, 8).padding(.vertical, 5).frame(minHeight: 30)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { browser.open(favorite) }
        .onHover { hovering = $0 }
        .draggable(favorite.id.uuidString)
        .help(Text(verbatim: ([favorite.url.absoluteString, favorite.note] + [favorite.tags.joined(separator: ", ")]).filter { !$0.isEmpty }.joined(separator: "\n")))
        .popover(isPresented: Binding(get: { store.editing == favorite.id }, set: { if !$0, store.editing == favorite.id { store.editing = nil } }), arrowEdge: .leading) {
            SavedFavoriteEditor(favorite: favorite) { store.editing = nil }
        }
        .contextMenu {
            Button("Open in New Tab", systemImage: "plus.square.on.square") { browser.newTab(url: favorite.url, in: browser.currentSpace, source: .bookmark) }
            Button("Copy Link", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(favorite.url.absoluteString, forType: .string)
            }
            Divider()
            Button("Edit", systemImage: "pencil") { store.editing = favorite.id }
            Menu("Move to", systemImage: "folder") {
                ForEach(store.folders) { folder in
                    Button { move(to: folder.id) } label: { Text(verbatim: folder.name) }.disabled(folder.id == favorite.folderID)
                }
                if favorite.folderID != nil { Button("No Folder") { move(to: nil) } }
                Divider()
                Button("New Folder") { let id = store.addFolder(); move(to: id); renaming = id }
            }
            Button("Show in Sidebar", systemImage: "sidebar.leading") {
                // Only leaves here once it's there: the sidebar may be full.
                browser.addFavorite(url: favorite.url, title: favorite.title)
                if browser.isFavorite(favorite.url) { withAnimation(Motion.snappy) { _ = store.remove(favorite.id) } }
            }
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive) { remove() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { browser.open(favorite) }
    }

    private func move(to folder: UUID?) { withAnimation(Motion.snappy) { store.change(favorite.id) { $0.folderID = folder } } }

    private func remove() {
        guard let undo = withAnimation(Motion.snappy, { store.remove(favorite.id) }) else { return }
        browser.showToast(String(localized: "Removed from More Favourites"), actions: [ToastAction(title: String(localized: "Undo")) { withAnimation(Motion.snappy) { undo() } }])
    }
}

/// The site as a heading you can rename, its note, tags to click on or off, and its folder. Saved when it closes.
private struct SavedFavoriteEditor: View {
    let favorite: SavedFavorite
    let done: () -> Void
    @State private var title = ""
    @State private var note = ""
    @State private var tags: [String] = []
    /// Its own tags first, then those used elsewhere. Fixed while it's open, so a click never moves a tag.
    @State private var shown: [String] = []
    @State private var newTag = ""
    @State private var folder: UUID?
    private var store: SavedFavorites { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                FaviconView(url: favorite.url, size: 28, letter: favorite.title)
                VStack(alignment: .leading, spacing: 1) {
                    TextField("Name", text: $title).textFieldStyle(.plain).font(.system(size: 14, weight: .semibold)).onSubmit(done)
                    Text(verbatim: URLNormalizer.displayHost(favorite.url)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TextField("Note", text: $note, prompt: Text("Add a note"), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...6).onSubmit(done)
            Divider()
            FlowLayout(spacing: 5) {
                ForEach(shown, id: \.self) { chip($0) }
                TextField("New Tag", text: $newTag).textFieldStyle(.plain).font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9).frame(width: 84, height: 22)
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                    .onSubmit { if newTag.trimmingCharacters(in: .whitespaces).isEmpty { done() } else { addTag() } }
                    .onChange(of: newTag) { if newTag.contains(",") { addTag() } }
            }
            Divider()
            Menu {
                Picker("Folder", selection: $folder) {
                    Text("No Folder").tag(UUID?.none)
                    ForEach(store.folders) { Text(verbatim: $0.name).tag(UUID?.some($0.id)) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(verbatim: store.folders.first { $0.id == folder }?.name ?? String(localized: "No Folder")).lineLimit(1)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .font(.system(size: 13)).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel(Text("Folder"))
        }
        .padding(16)
        .frame(width: 270)
        .onAppear {
            title = favorite.title; note = favorite.note; tags = favorite.tags; folder = favorite.folderID
            shown = favorite.tags + store.tags.filter { !favorite.tags.contains($0) }.prefix(10)
        }
        .onDisappear(perform: save)
    }

    private func chip(_ tag: String) -> some View {
        let on = tags.contains(tag)
        return Button { if on { tags.removeAll { $0 == tag } } else { tags.append(tag) } } label: {
            SavedTag(tag: tag, isOn: on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func addTag() {
        for tag in SavedFavorites.tags(from: newTag) {
            if !shown.contains(tag) { shown.append(tag) }
            if !tags.contains(tag) { tags.append(tag) }
        }
        newTag = ""
    }

    private func save() {
        // A tag still being typed counts too. Worked out here: state set while the view goes away may not stick.
        let all = tags + SavedFavorites.tags(from: newTag).filter { !tags.contains($0) }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        store.change(favorite.id) {
            if !name.isEmpty { $0.title = name }
            $0.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.tags = all
            $0.folderID = folder
        }
    }
}
