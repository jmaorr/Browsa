import SwiftUI
import BrowserCore
import Suggest

/// A Space's pinned tabs and ordinary folders, as rows with a site icon and a title, as on the Mac.
/// One view for the sidebar, the tab gallery and the new tab sheet.
///
/// - Folders open and close with a tap (saved, like the Mac's), nest, and set what they hold in by a
///   step per level. A closed folder shows how many tabs it holds.
/// - Long press a tab: Unpin, Move to (a folder, out of its folder, a new folder), Rename, Duplicate,
///   Move to Space, Unload. Long press a folder: Rename, Delete (its tabs stay pinned).
/// - Drag to reorder within a level. In the sidebar's `List` that's the list's own move; elsewhere a
///   reorderable stack. A drag that would change level does nothing: "Move to" does that.
/// - Live Folders are the Mac's alone for now and aren't shown (`BrowserState.pinnedRows`).
struct PinnedList: View {
    enum Mode {
        /// Rows for a `List` the caller owns, reordered with the list's move.
        case inList
        /// Its own stack of rows, reorderable by dragging or not.
        case stack(reorderable: Bool)
    }

    @Environment(BrowserState.self) private var browser
    let space: Space
    var mode: Mode = .stack(reorderable: false)
    /// What tapping a tab does. The gallery grows the tab back to the page; elsewhere it's selected.
    var onSelect: ((BrowserTab) -> Void)? = nil
    /// A folder this list just made with "New Folder", waiting for its name. Kept here, not on the
    /// browser, so only this list's row asks (the sidebar and a sheet can show the same folder).
    @State private var naming: UUID?

    var body: some View {
        let rows = browser.pinnedRows(in: space)
        let tree = space.pinnedTree
        switch mode {
        case .inList:
            ForEach(rows) { row in
                PinnedRowView(row: row, space: space, tree: tree, height: TabRow.pitch - 2, naming: $naming, onSelect: select)
                    .spaceCascade(index: rows.firstIndex(of: row) ?? 0, distance: 140, spaceSwitch: browser.lastSpaceSwitch)
            }
            .onMove { source, destination in
                guard let i = source.first else { return }
                move(rows[i].id, place: PinnedOutline.listMove(rows[i].id, toOffset: destination, rows: rows, layout: tree))
            }
        case .stack(let reorderable):
            if reorderable {
                VStack(spacing: 2) {
                    ForEach(rows) { row($0, tree: tree) }
                        .reorderable()
                }
                .reorderContainer(for: PinnedRow.self) { difference in
                    guard let id = difference.sources.first else { return }
                    let before: UUID? = switch difference.destination.position {
                    case .before(let target): target
                    case .end: nil
                    }
                    move(id, place: PinnedOutline.listMove(id, before: before, rows: rows, layout: tree))
                }
            } else {
                VStack(spacing: 2) {
                    ForEach(rows) { row($0, tree: tree) }
                }
            }
        }
    }

    /// Outside the sidebar's list there are no row insets, so rows take the full 44 points themselves.
    private func row(_ row: PinnedRow, tree: [PinnedNode]) -> some View {
        PinnedRowView(row: row, space: space, tree: tree, height: TabRow.pitch, naming: $naming, onSelect: select)
    }

    private func select(_ tab: BrowserTab) {
        if let onSelect { onSelect(tab) } else { browser.select(tab) }
    }

    private func move(_ id: UUID, place: PinnedPlace?) {
        guard let place else { return }
        withAnimation(Motion.snappy) { browser.movePinned(id, to: place, in: space) }
    }
}

/// How far each folder level sets its rows in, as in the mockups.
private let indentStep: CGFloat = 24

/// One line of the pinned section: a tab or a folder.
private struct PinnedRowView: View {
    @Environment(BrowserState.self) private var browser
    let row: PinnedRow
    let space: Space
    let tree: [PinnedNode]
    let height: CGFloat
    @Binding var naming: UUID?
    let onSelect: (BrowserTab) -> Void

    var body: some View {
        if row.isFolder {
            if let folder = PinnedOutline.folder(row.id, in: tree) {
                PinnedFolderRow(folder: folder, depth: row.depth, space: space,
                                count: PinnedOutline.tabCount(inFolder: folder.id, in: tree),
                                height: height, naming: $naming)
            }
        } else if let tab = space.pinned.first(where: { $0.id == row.id }) {
            PinnedTabRow(tab: tab, depth: row.depth, space: space, tree: tree, height: height,
                         naming: $naming, onSelect: onSelect)
        }
    }
}

private struct PinnedTabRow: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab
    let depth: Int
    let space: Space
    let tree: [PinnedNode]
    let height: CGFloat
    @Binding var naming: UUID?
    let onSelect: (BrowserTab) -> Void
    @State private var renaming: BrowserTab?

    var body: some View {
        let selected = tab.id == space.selectedTabID
        Button { onSelect(tab) } label: {
            TabRowLabel(tab: tab, selected: selected, indent: CGFloat(depth) * indentStep, height: height)
        }
        .buttonStyle(.plain)
        .contextMenu { menu }
        .renameTabAlert($renaming)
        .accessibilityLabel("\(tab.displayTitle), pinned")
        .accessibilityValue(selected ? "Current tab" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var menu: some View {
        Button("Unpin", systemImage: "pin.slash") { withAnimation(Motion.snappy) { browser.togglePinned(tab) } }
        Menu("Move to", systemImage: "folder") {
            ForEach(PinnedOutline.moveTargets(for: tab.id, in: tree)) { entry in
                Button(entry.folder.name, systemImage: "folder") {
                    withAnimation(Motion.snappy) { browser.movePinned(tab.id, toFolder: entry.folder.id, in: space) }
                }
            }
            if depth > 0 {
                Button("Out of Folder", systemImage: "arrow.up.left") {
                    withAnimation(Motion.snappy) { browser.movePinned(tab.id, toFolder: nil, in: space) }
                }
            }
            Divider()
            Button("New Folder", systemImage: "folder.badge.plus") {
                withAnimation(Motion.snappy) {
                    naming = browser.newPinnedFolder(in: space, holding: tab)
                }
            }
        }
        Button("Rename", systemImage: "pencil") { renaming = tab }
        if tab.url != nil {
            Button("Duplicate", systemImage: "plus.square.on.square") { browser.duplicate(tab) }
            if let url = tab.url, !browser.isFavorite(url) {
                Button("Add to Favourites", systemImage: "star") { withAnimation(Motion.snappy) { browser.makeFavorite(tab) } }
            }
        }
        MoveToSpaceMenu(tab: tab, from: space)
        Divider()
        Button("Unload", systemImage: "moon.zzz", role: .destructive) { browser.close(tab) }
    }
}

private struct PinnedFolderRow: View {
    @Environment(BrowserState.self) private var browser
    let folder: PinnedFolder
    let depth: Int
    let space: Space
    let count: Int
    let height: CGFloat
    @Binding var naming: UUID?
    @State private var renaming: PinnedFolder?
    @State private var name = ""

    var body: some View {
        Button {
            withAnimation(Motion.snappy) { browser.setPinnedFolder(folder.id, open: !folder.isOpen, in: space) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folder.isOpen ? 90 : 0))
                    .frame(width: 12)
                Image(systemName: "folder.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(folder.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                if !folder.isOpen, count > 0 {
                    Text(verbatim: "\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 10 + CGFloat(depth) * indentStep)
            .padding(.trailing, 10)
            .frame(minHeight: height)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename", systemImage: "pencil") { startRename() }
            Button("Delete Folder", systemImage: "folder.badge.minus", role: .destructive) {
                withAnimation(Motion.snappy) { browser.removePinnedFolder(folder.id, in: space) }
            }
        }
        .alert("Rename Folder", item: $renaming) { folder in
            TextField("Name", text: $name)
            Button("Save") { browser.renamePinnedFolder(folder.id, to: name, in: space) }
            Button("Cancel", role: .cancel) {}
        }
        // A folder just made from "New Folder" asks for its name.
        .onAppear { if naming == folder.id { startRename() } }
        .onChange(of: naming) { _, id in if id == folder.id { startRename() } }
        .accessibilityLabel("\(folder.name), folder")
        .accessibilityValue(folder.isOpen ? "Open" : (count == 1 ? "Closed, 1 tab" : "Closed, \(count) tabs"))
        .accessibilityHint(folder.isOpen ? "Double-tap to close." : "Double-tap to open.")
    }

    private func startRename() {
        if naming == folder.id { naming = nil }
        name = folder.name
        renaming = folder
    }
}

/// "Move to Space": the other ordinary Spaces. The tab goes to the top of that Space's Today.
struct MoveToSpaceMenu: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab
    let from: Space

    var body: some View {
        let others = browser.regularSpaces.filter { $0.id != from.id }
        if !tab.isPrivate, !others.isEmpty {
            Menu("Move to Space", systemImage: "rectangle.portrait.and.arrow.right") {
                ForEach(others) { s in
                    Button(s.name, systemImage: s.symbol) { withAnimation(Motion.snappy) { browser.move(tab, to: s) } }
                }
            }
        }
    }
}

/// A tab's line in a list: icon and title, raised when it's the current tab.
struct TabRowLabel: View {
    let tab: BrowserTab
    let selected: Bool
    var indent: CGFloat = 0
    /// 42 in the sidebar's list, whose row insets add a point above and below; 44 elsewhere.
    var height: CGFloat = TabRow.pitch - 2
    /// Room kept clear at the end of the row, for a button laid over it.
    var trailingRoom: CGFloat = 0

    var body: some View {
        HStack(spacing: 10) {
            if let url = tab.url { FaviconView(url: url, size: 20) }
            else { Image(systemName: "globe").frame(width: 20) }
            Text(tab.displayTitle).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 10 + indent)
        .padding(.trailing, 10 + trailingRoom)
        .frame(minHeight: height)
        .background(selected ? AnyShapeStyle(TabRow.selectedFill) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(selected ? TabRow.selectedShadow : 0), radius: 3, y: 1)
        .contentShape(.rect)
    }
}

extension View {
    /// Asks for a tab's new name while `tab` is set. An empty name goes back to the page's title.
    func renameTabAlert(_ tab: Binding<BrowserTab?>) -> some View {
        modifier(RenameTabAlert(tab: tab))
    }
}

private struct RenameTabAlert: ViewModifier {
    @Environment(BrowserState.self) private var browser
    @Binding var tab: BrowserTab?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: tab?.id) { name = tab?.displayTitle ?? "" }
            .alert("Rename Tab", item: $tab) { tab in
                TextField("Name", text: $name)
                Button("Save") { browser.rename(tab, to: name) }
                Button("Cancel", role: .cancel) {}
            }
    }
}
