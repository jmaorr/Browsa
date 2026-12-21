import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// The part of the sidebar that belongs to the current space. It slides out and the new space's
/// tabs cascade in when the space changes, and all of it stays clipped inside the sidebar.
struct SpaceTabs: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    private var density: TabDensity { browser.displayedTabDensity }
    @State private var scroll = ScrollPosition()
    @State private var listFrame: CGRect = .zero
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0

    /// A row in a section: a tab, a pinned folder, or the gap a dragged row would land in.
    private struct Slot: Identifiable {
        enum Kind {
            case tab(BrowserTab)
            case folder(PinnedFolder)
            case gap
        }
        let id: String
        let kind: Kind
        /// How many folders in it sits.
        var depth = 0
        /// The row being dragged, folded to nothing where it was. Its row has to stay in the view
        /// tree, or SwiftUI drops the drag gesture that's carrying it.
        var collapsed = false
        static func gap(depth: Int = 0) -> Slot { Slot(id: "gap", kind: .gap, depth: depth) }
        @MainActor static func tab(_ tab: BrowserTab, depth: Int = 0, collapsed: Bool = false) -> Slot {
            Slot(id: tab.id.uuidString, kind: .tab(tab), depth: depth, collapsed: collapsed)
        }
        static func folder(_ folder: PinnedFolder, depth: Int, collapsed: Bool = false) -> Slot {
            Slot(id: folder.id.uuidString, kind: .folder(folder), depth: depth, collapsed: collapsed)
        }
    }

    /// Today's tabs with a gap where the dragged one would land, and the dragged one folded away at
    /// its old place.
    private func todaySlots(_ tabs: [BrowserTab]) -> [Slot] {
        var slots = tabs.filter { !dragging.isLifted($0.id) }.map { Slot.tab($0) }
        if let target = dragging.target, target.isToday {
            slots.insert(.gap(), at: min(target.index, slots.count))
        }
        if let i = tabs.firstIndex(where: { dragging.isLifted($0.id) }) {
            slots.insert(.tab(tabs[i], collapsed: true), at: min(i, slots.count))
        }
        return slots
    }

    /// The pinned tabs and folders as laid out, with the gap and the dragged row folded away, the
    /// same way. A dragged folder takes what it holds with it.
    private func pinnedSlots(in space: Space, gapAllowed: Bool) -> [Slot] {
        let tree = space.pinnedTree
        let tabs = Dictionary(space.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func slot(_ row: PinnedRow, collapsed: Bool = false) -> Slot? {
            if row.isFolder {
                return PinnedOutline.folder(row.id, in: tree).map { Slot.folder($0, depth: row.depth, collapsed: collapsed) }
            }
            return tabs[row.id].map { Slot.tab($0, depth: row.depth, collapsed: collapsed) }
        }
        let lifted = dragging.liftedID
        var slots = browser.pinnedRows(in: space, hiding: lifted).compactMap { slot($0) }
        if gapAllowed, case .pinned(let i, let depth)? = dragging.target {
            slots.insert(.gap(depth: depth), at: min(i, slots.count))
        }
        let all = browser.pinnedRows(in: space)
        if let lifted, let i = all.firstIndex(where: { $0.id == lifted }), let s = slot(all[i], collapsed: true) {
            slots.insert(s, at: min(i, slots.count))
        }
        return slots
    }

    /// New rows come in from a full sidebar's width away, as the old list leaves by the same amount,
    /// so a space switch reads as one sideways slide.
    private var slideDistance: CGFloat { listFrame.width > 0 ? listFrame.width : 240 }

    /// Whether there are Today tabs besides the one on screen (or shown in a split) to clear.
    private func canClearToday(in space: Space) -> Bool {
        !space.isPrivate && browser.listedToday(in: space).contains { !browser.shownTabIDs.contains($0.id) }
    }

    var body: some View {
        let space = browser.currentSpace
        // Dragging with nothing else pinned: a zone to drop on stands in for the Pinned section.
        let pinZone = dragging.lift != nil && !space.isPrivate && browser.pinnedRows(in: space, hiding: dragging.liftedID).isEmpty
        let pinned = pinnedSlots(in: space, gapAllowed: !pinZone)
        let today = todaySlots(browser.todayRows(in: space))
        // The whole list is the unit that slides: its id is the space, and a transition on the list
        // inside a ScrollView is ignored (it only cross-faded).
        ZStack {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    // Spaces are named by their icon in the switcher below, so only a private space gets a header.
                    if space.isPrivate {
                        SpaceHeader(space: space)
                            .padding(.bottom, 4)
                    } else {
                        Color.clear.frame(height: density == .compact ? 4 : 6)
                    }

                    // Dragging with nothing pinned yet: somewhere to pin, and what pinning means.
                    if pinZone {
                        PinDropZone(targeted: dragging.target?.isPinned == true,
                                    landing: dragging.settling && dragging.target?.isPinned == true)
                            // As tall as a pinned row and the air under it, so nothing jumps when it lands.
                            .frame(height: 44)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                                dragging.pinZoneFrame = $0
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }

                    ForEach(Array(pinned.enumerated()), id: \.element.id) { i, slot in
                        row(slot, in: space)
                            .spaceCascade(index: i, distance: slideDistance, spaceSwitch: browser.lastSpaceSwitch)
                    }

                    // A little air between pinned and Today, rather than a rule.
                    if pinned.contains(where: { !$0.collapsed }) {
                        Color.clear.frame(height: density == .compact ? 6 : 8)
                    }

                    NewTabRow(space: space)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                            dragging.newTabFrame = $0
                        }

                    ForEach(Array(today.enumerated()), id: \.element.id) { i, slot in
                        row(slot, in: space)
                            .spaceCascade(index: i + pinned.count + 1, distance: slideDistance, spaceSwitch: browser.lastSpaceSwitch)
                    }

                    Color.clear.frame(height: density == .compact ? 24 : 40)
                }
                .padding(.leading, density == .compact ? 6 : 10)
                .padding(.trailing, browser.sidebarTrailingInset(leading: density == .compact ? 6 : 10))
            }
            // Right-click the sidebar's empty space to add to it; rows have their own menus.
            .contextMenu {
                Button("New Tab", systemImage: "plus") { browser.showCommandBar(.newTab) }
                if !space.isPrivate {
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        withAnimation(Motion.snappy) { browser.newPinnedFolder() }
                    }
                    Divider()
                    Button("Live Folders…", systemImage: "folder.fill.badge.gearshape") { browser.openLibrary("live-folders") }
                }
                // Clearing Today lives in menus, not beside New Tab: on hover next to it, it was
                // one slip of the click away from closing every tab but this one.
                if canClearToday(in: space) {
                    Divider()
                    Button("Clear Today's Tabs…", systemImage: "xmark.circle") {
                        withAnimation(Motion.spring) { browser.clearToday() }
                    }
                    .help("Close this space's other Today tabs")
                }
            }
            .scrollIndicators(.never)
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: [CGFloat].self) { g in
                [g.contentOffset.y, max(0, g.contentSize.height - g.containerSize.height)]
            } action: { _, v in offset = v[0]; maxOffset = v[1] }
            .id(space.id)
            .transition(.spaceListChange)
        }
        // However the space changes (a swipe, a key, a click), the old list slides out as the new one
        // slides in. Swipes and keys change it outside any animation, so the old list used to vanish.
        .animation(Motion.spring, value: space.id)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: { listFrame = $0 }
        // Dragging near the top or bottom edge scrolls the list, so any slot can be reached.
        .task(id: dragging.lift != nil) {
            guard dragging.lift != nil else { return }
            while !Task.isCancelled {
                let speed = dragging.autoscrollSpeed(in: listFrame)
                if speed != 0, maxOffset > 0 {
                    let next = min(max(offset + speed, 0), maxOffset)
                    if next != offset {
                        scroll.scrollTo(y: next)
                        dragging.retarget?()
                    }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .frame(maxHeight: .infinity)
        // Tabs sliding between spaces never spill out of the sidebar.
        .clipped()
    }

    @ViewBuilder private func row(_ slot: Slot, in space: Space) -> some View {
        let inset = CGFloat(slot.depth) * SidebarDragging.indent
        switch slot.kind {
        case .tab(let tab):
            DraggableTabRow(tab: tab, space: space, collapsed: slot.collapsed, inset: inset)
        case .folder(let folder):
            DraggableFolderRow(folder: folder, space: space, collapsed: slot.collapsed, inset: inset)
        case .gap:
            SunkenSlot(cornerRadius: 9, active: true)
                .frame(height: density.slotHeight)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    dragging.gapFrame = $0
                }
                .padding(.leading, inset)
                .transition(.opacity)
        }
    }
}

/// A tab row that can be picked up and dragged around the sidebar.
private struct DraggableTabRow: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    let tab: BrowserTab
    let space: Space
    /// Being dragged: folded to nothing, but kept so its gesture lives on.
    let collapsed: Bool
    /// Set in by the folders it's in.
    var inset: CGFloat = 0
    @GestureState private var held = false

    var body: some View {
        SidebarRow(tab: tab, selected: browser.rowTabs(tab).contains { $0.id == browser.selectedTabID(in: space) })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                if !collapsed { dragging.rowFrames[tab.id] = $0 }
            }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragging.coordinateSpace))
                .updating($held) { _, held, _ in held = true }
                .onChanged { dragging.changed(tab, $0, in: space, browser: browser) }
                .onEnded { _ in dragging.ended(tab, in: space, browser: browser) })
            // A drag the system cancels (no onEnded) still puts the tab down.
            .onChange(of: held) { _, now in
                if !now, dragging.isLifted(tab.id) { dragging.ended(tab, in: space, browser: browser) }
            }
            .frame(height: collapsed ? 0 : nil, alignment: .top)
            .opacity(collapsed ? 0 : 1)
            .clipped()
            // Cancels the stack's spacing, so the folded row takes no room at all.
            .padding(.bottom, collapsed ? -2 : 0)
            // Outside the measured frame, so a row in a folder is measured where it's drawn.
            .padding(.leading, inset)
    }
}

/// A pinned folder's line: click to open or close it, double-click to rename, drag it anywhere
/// among the pinned (into other folders too), and drop tabs on it to put them inside.
private struct DraggableFolderRow: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    let folder: PinnedFolder
    let space: Space
    let collapsed: Bool
    var inset: CGFloat = 0
    @GestureState private var held = false
    @State private var hovering = false
    @State private var draft: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        let targeted = dragging.target == .folder(folder.id)
        ZStack {
            if draft != nil {
                HStack(spacing: 10) {
                    FolderIcon(isOpen: folder.isOpen)
                    TextField("Folder Name", text: Binding(get: { draft ?? "" }, set: { draft = $0 }))
                        .textFieldStyle(.plain)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { draft = nil; browser.renamingFolderID = nil }
                        .onChange(of: nameFocused) { if !nameFocused { commitRename() } }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .frame(height: 34)
                .background(SelectedFill(), in: .rect(cornerRadius: 9, style: .continuous))
            } else {
                FolderRowLabel(folder: folder, hovering: hovering)
                    .background {
                        if targeted { SunkenSlot(cornerRadius: 9, active: true) }
                    }
            }
        }
        .contentShape(.rect)
        .onTapGesture { toggle() }
        .simultaneousGesture(TapGesture(count: 2).onEnded { startRename() })
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu { menu }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
            if !collapsed { dragging.rowFrames[folder.id] = $0 }
        }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragging.coordinateSpace))
            .updating($held) { _, held, _ in held = true }
            .onChanged { dragging.changed(folder: folder.id, from: $0.startLocation, to: $0.location, in: space, browser: browser) }
            .onEnded { _ in dragging.ended(folder: folder.id, in: space, browser: browser) }, isEnabled: draft == nil)
        .onChange(of: held) { _, now in
            if !now, dragging.isLifted(folder.id) { dragging.ended(folder: folder.id, in: space, browser: browser) }
        }
        .animation(Motion.snappy, value: targeted)
        .onAppear { if browser.renamingFolderID == folder.id { startRename() } }
        .onChange(of: browser.renamingFolderID) { _, id in if id == folder.id { startRename() } }
        .help(folder.name)
        .frame(height: collapsed ? 0 : nil, alignment: .top)
        .opacity(collapsed ? 0 : 1)
        .clipped()
        .padding(.bottom, collapsed ? -2 : 0)
        .padding(.leading, inset)
    }

    @ViewBuilder private var menu: some View {
        if let live = folder.live {
            Text(live.lastError ?? browser.library.lastChecked(live, folder: folder.id).map { "Updated " + Self.ago.localizedString(for: $0, relativeTo: .now) } ?? "Checking…")
            if live.kind == .githubPullRequests {
                // These act on this folder (and any other Pull Requests folder) straight away.
                ForEach(GitHubPulls.Filter.allCases, id: \.self) { filter in
                    Toggle(filter.title, isOn: Binding(
                        get: { browser.library.gitHubFilters.contains(filter) },
                        set: { browser.library.setGitHubFilter(filter, on: $0) }))
                }
                // Just this space: a work org here, your own repos in another.
                let owners = browser.library.gitHubOwners[space.id] ?? GitHubOwners()
                if owners.seen.count > 1 {
                    Menu("Organisations", systemImage: "building.2") {
                        ForEach(owners.seen, id: \.self) { owner in
                            Toggle(owner, isOn: Binding(
                                get: { !(browser.library.gitHubOwners[space.id]?.hidden.contains(owner) ?? false) },
                                set: { browser.library.setGitHubOwner(owner, shown: $0, in: space) }))
                        }
                    }
                }
            }
            if live.kind == .gitlabMergeRequests {
                // These act on this folder (and any other Merge Requests folder) straight away.
                ForEach(GitLabMergeRequests.Filter.allCases, id: \.self) { filter in
                    Toggle(filter.title, isOn: Binding(
                        get: { browser.library.gitLabFilters.contains(filter) },
                        set: { browser.library.setGitLabFilter(filter, on: $0) }))
                }
            }
            Divider()
            Button("Mark All as Read", systemImage: "circle.slash") {
                withAnimation(Motion.snappy) { browser.library.markAllLiveRead(folder.id, in: space) }
            }
            .disabled(live.unreadCount == 0)
            Button("Copy Links as Markdown", systemImage: "link") { browser.library.copyLinksAsMarkdown(folder, in: space) }
            Button("Rename Folder…", systemImage: "pencil") { startRename() }
            Divider()
            Button(live.kind == .githubPullRequests ? "Remove Pull Requests"
                   : live.kind == .gitlabMergeRequests ? "Remove Merge Requests"
                   : "Unfollow \(folder.name)", systemImage: "folder.badge.minus") {
                withAnimation(Motion.snappy) { browser.library.removeLiveFolder(folder.id, in: space) }
            }
            .help("Its items go too. Tabs you put in it yourself stay pinned.")
        } else {
            Button("Rename Folder…", systemImage: "pencil") { startRename() }
            Button(folder.isOpen ? "Close Folder" : "Open Folder", systemImage: folder.isOpen ? "folder" : "folder.fill") { toggle() }
            Button("New Folder Inside", systemImage: "folder.badge.plus") {
                withAnimation(Motion.snappy) {
                    if !folder.isOpen { browser.library.setPinnedFolder(folder.id, open: true, in: space) }
                    browser.renamingFolderID = browser.library.newPinnedFolder(in: space, at: PinnedPlace(parent: folder.id, index: 0))
                }
            }
            Divider()
            Button("Remove Folder", systemImage: "folder.badge.minus") {
                withAnimation(Motion.snappy) { browser.library.removePinnedFolder(folder.id, in: space) }
            }
            .help("Its tabs stay pinned, where the folder was.")
        }
    }

    private static let ago: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private func toggle() {
        guard draft == nil else { return }
        withAnimation(Motion.quick) { browser.library.setPinnedFolder(folder.id, open: !folder.isOpen, in: space) }
        if !folder.isOpen, folder.live != nil { browser.library.refreshLiveFolderIfStale(folder.id, in: space) }
    }

    private func startRename() {
        guard draft == nil else { return }
        draft = folder.name
        DispatchQueue.main.async {
            nameFocused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }

    private func commitRename() {
        guard let name = draft else { return }
        draft = nil
        if browser.renamingFolderID == folder.id { browser.renamingFolderID = nil }
        browser.library.renamePinnedFolder(folder.id, to: name, in: space)
    }
}

/// How a pinned folder's line looks: its icon, name, and when closed, how many tabs it holds.
struct FolderRowLabel: View {
    let folder: PinnedFolder
    var hovering = false
    /// Raised, as when it's being dragged.
    var selected = false

    var body: some View {
        HStack(spacing: 10) {
            if let live = folder.live {
                LiveFolderIcon(kind: live.kind, isOpen: folder.isOpen)
            } else {
                FolderIcon(isOpen: folder.isOpen)
            }
            Text(folder.name)
                .lineLimit(1)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            // One trailing slot, the same place a tab row's badges sit: the chevron while the pointer
            // is over the folder, otherwise its count. Checking for new items happens quietly.
            ZStack(alignment: .trailing) {
                if hovering {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(folder.isOpen ? 90 : 0))
                        .frame(width: 16, height: 16)
                } else if let live = folder.live, live.unreadCount > 0, !folder.isOpen {
                    // Closed: how many are new. Open, each new item shows its own dot.
                    SidebarBadge(text: "\(live.unreadCount)")
                        .help(live.unreadCount == 1 ? "1 new item" : "\(live.unreadCount) new items")
                } else if let error = folder.live?.lastError {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .help(error)
                } else if !folder.isOpen, folder.live == nil {
                    let count = PinnedOutline.tabIDs(folder.children).count
                    if count > 0 {
                        Text(verbatim: "\(count)")
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 16)
                    }
                }
            }
            .frame(minWidth: 18, alignment: .trailing)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovering ? 0.06 : 0)))
        }
    }
}

/// A small count at the end of a sidebar row: neutral, so it doesn't pull the eye.
struct SidebarBadge: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .semibold)).monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
            .background(.primary.opacity(0.08), in: .capsule)
            .transition(.scale.combined(with: .opacity))
    }
}

/// A live folder's icon: its source's site icon, so a GitHub folder and a blog's folder tell apart
/// at a glance, with the same small bounce as it opens and closes.
private struct LiveFolderIcon: View {
    let kind: LiveSourceKind
    let isOpen: Bool

    private var site: URL? {
        switch kind {
        case .feed(let url): URL(string: "https://\(url.host() ?? "")")
        case .github, .githubPullRequests: URL(string: "https://github.com")
        case .gitlabMergeRequests: URL(string: "https://gitlab.com")
        }
    }

    var body: some View {
        Group {
            if let site { FaviconView(url: site, size: 16, chip: true) } else { Image(systemName: "folder") }
        }
        .frame(width: 16, height: 16)
        .keyframeAnimator(initialValue: 1.0, trigger: isOpen) { view, scale in
            view.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(0.82, duration: 0.1, spring: .snappy)
            SpringKeyframe(1, duration: 0.3, spring: .bouncy(extraBounce: 0.2))
        }
    }
}

private struct FolderIcon: View {
    let isOpen: Bool

    var body: some View {
        // One icon whether open or closed (the chevron and the rows say which); it gives a small
        // bounce as it opens or closes.
        Image(systemName: "folder")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .symbolEffect(.bounce.down, options: .speed(1.6), value: isOpen)
            .frame(width: 16, height: 16)
    }
}

/// Shown while a tab is dragged and nothing is pinned yet: drop above New Tab to pin.
private struct PinDropZone: View {
    var targeted: Bool
    /// The tab is settling into the zone: the words step aside for it.
    var landing = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "pin.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(targeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 24)
                .background(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.primary.opacity(0.06)), in: .circle)
            VStack(alignment: .leading, spacing: 0) {
                Text("Drop here to pin")
                    .font(.system(size: 12, weight: .semibold))
                Text("Pinned tabs are never cleared.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .opacity(landing ? 0 : 1)
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background { SunkenSlot(cornerRadius: 10, active: targeted) }
        .animation(Motion.snappy, value: targeted)
    }
}

private struct SpaceHeader: View {
    @Environment(Browser.self) private var browser
    let space: Space

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: space.symbol)
                .font(.system(size: 11, weight: .semibold))
            Text(space.name)
                .font(.system(size: 13, weight: .bold))
            Spacer()
            if space.isPrivate {
                Button("Close All") { withAnimation(Motion.spring) { browser.closePrivateSpace() } }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }
}

/// The New Tab row. Clearing Today's tabs is on its right-click menu, not beside the click: on
/// hover next to New Tab it was one slip away from closing every tab but the one on screen.
private struct NewTabRow: View {
    @Environment(Browser.self) private var browser
    let space: Space
    @State private var hovering = false

    private var density: TabDensity { browser.displayedTabDensity }
    private var compact: Bool { density == .compact }

    private var canClear: Bool {
        !space.isPrivate && browser.listedToday(in: space).contains { !browser.shownTabIDs.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16, height: 16)
            if !compact {
                Text("New Tab")
                Spacer()
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.leading, compact ? 0 : 8)
        .padding(.trailing, 6)
        .frame(height: density.rowHeight)
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: compact ? 7 : 8, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { browser.showCommandBar(.newTab) }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu {
            Button("New Tab", systemImage: "plus") { browser.showCommandBar(.newTab) }
            if canClear {
                Button("Clear Today's Tabs…", systemImage: "xmark.circle") {
                    withAnimation(Motion.spring) { browser.clearToday() }
                }
                .help("Close this space's other Today tabs")
            }
        }
        .help(Shortcuts.shared.help("New Tab", .newTab))
    }
}

/// One tab in the sidebar.
struct TabRow: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let selected: Bool
    /// Drawn under the pointer while dragged.
    var isLifted = false
    @State private var hovering = false
    /// Renaming in place: double-click the tab, or Rename Tab… in its menu.
    @State private var draft: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                TabIcon(tab: tab, size: 16)
                    .opacity(tab.isLoading && tab.estimatedProgress < 0.5 ? 0.35 : 1)
                if tab.isLoading && tab.estimatedProgress < 0.5 {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 16, height: 16)
            if draft != nil {
                TextField("Tab Name", text: Binding(get: { draft ?? "" }, set: { draft = $0 }),
                          prompt: Text(tab.title.isEmpty ? "Tab Name" : tab.title))
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { draft = nil }
                    .onChange(of: nameFocused) { if !nameFocused { commitRename() } }
                    // Renaming a tab that isn't the selected one: switching to any tab keeps the name too.
                    .onChange(of: browser.currentTab?.id) { commitRename() }
            } else {
                Text(tab.displayTitle)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 0)
            if let call = tab.call {
                CallBadge(call: call)
                    .transition(.scale.combined(with: .opacity))
            } else if tab.media.showsControls, !isLifted {
                TabMediaControls(tab: tab, hovering: hovering)
                    .transition(.scale.combined(with: .opacity))
            }
            // Its process has been flat out for a while: a red dot that opens into the CPU figure on
            // hover. A click opens the Performance panel.
            if PerformanceMonitor.shared.stuckTabs.contains(tab.id), !isLifted {
                StuckTabBadge(tabID: tab.id, expanded: hovering)
                    .transition(.scale.combined(with: .opacity))
            }
            // New in a live folder, not opened yet.
            if browser.library.liveUnread.contains(tab.id), !hovering {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .frame(width: 16, height: 16)
                    .help("New")
                    .transition(.scale.combined(with: .opacity))
            }
            let notes = openNoteCount(tab.url, in: browser.library)
            if notes > 0 {
                // Stays put and slides left when the close button comes in on hover. A click opens
                // this tab's notes.
                Button {
                    browser.select(tab)
                    if browser.panel != "notes" { browser.showPanel("notes") }
                } label: {
                    Text(verbatim: "\(notes)")
                        .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(NoteColor.ink)
                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
                        .background(NoteColor.pin.opacity(0.85), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(notes == 1 ? "1 open note. Click to show it." : "\(notes) open notes. Click to show them.")
                .transition(.scale.combined(with: .opacity))
            }
            if hovering, !isLifted {
                Button { withAnimation(Motion.snappy) { tab.isPinned ? browser.offload(tab) : browser.close(tab) } } label: {
                    Image(systemName: tab.isPinned ? "minus" : "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(.primary.opacity(0.12), in: .rect(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(tab.isPinned ? "Offload Tab" : Shortcuts.shared.help("Close Tab", .close))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background {
            // With Liquid Glass on, only the active row is drawn by the glass modifier below.
            if !(browser.liquidGlass(for: .activeTab) && selected) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovering ? 0.06 : 0)))
                    .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 1.5, y: 1)
            }
        }
        .liquidGlass(browser.liquidGlass(for: .activeTab) && selected,
                     in: .rect(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { browser.select(tab) }
        // Alongside the single click, so selecting a tab never waits to see if a second click follows.
        .simultaneousGesture(TapGesture(count: 2).onEnded { startRename() })
        // Moving to another tab, however it happens, finishes a rename left open (clicking a row
        // doesn't take focus from the field, so its own focus change never comes).
        .onChange(of: selected) { if !selected { commitRename() } }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu { TabMenu(tab: tab, rename: startRename) }
        // The tooltip carries the tab's name, with the address only when there is no name.
        .help(tab.displayTitle.isEmpty ? (tab.url?.absoluteString ?? "New Tab") : tab.displayTitle)
        // Resting the pointer on the row previews the page, in a card beside the sidebar rather
        // than one that covers the tab list.
        .tabHoverPreview(tab: tab, browser: browser, arrowEdge: .trailing)
    }

    private func startRename() {
        guard draft == nil else { return }
        draft = tab.displayTitle
        DispatchQueue.main.async {
            nameFocused = true
            // The whole name selected, so typing replaces it, as when renaming in Finder.
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }

    /// Keeps the new name, or goes back to the page's own title when the field is left empty.
    private func commitRename() {
        guard let name = draft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        draft = nil
        tab.customTitle = name.isEmpty || name == tab.title ? nil : name
        browser.library.scheduleSave()
    }
}
/// Compact density's row: the icon alone, centred in the narrow rail, with the close button that
/// comes in on hover (a minus for pinned tabs). The title and address live in the tooltip and the
/// hover preview; renaming stays in the full sidebar, which has room for the field. Kept as its
/// own small struct: a second density branch inside TabRow's body blew up the type checker.
struct CompactTabRow: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    let tab: BrowserTab
    let selected: Bool
    /// Drawn under the pointer while dragged.
    var isLifted = false
    @State private var hovering = false
    /// The tile's frame in the sidebar's coordinate space, to know when the rail's scroll clip
    /// would reach the badge's upward overhang.
    @State private var tileFrame: CGRect?
    /// An AppKit anchor on the tile, so the hover poller can reason in window points.
    @State private var anchor = PopupAnchor()
    /// SpikeBrowsa screenshots can't synthesize a real pointer hover (tracking areas ignore
    /// posted events), so DEBUG builds can force the hover state — same trick as
    /// `WindowButtonsForceHover` in WindowButtons.swift.
    private var showHover: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "CompactRowForceHover") { return true }
        #endif
        return hovering && !isLifted
    }

    /// Enters claim the hover; exits are judged geometrically by the poller below. The badge
    /// overhangs the row's frame and the button on top of it occludes the hover catcher, so
    /// enter/exit events alone dropped the hover mid-reach and deleted the badge under the
    /// pointer — which also made it unclickable.
    private func claimHover() {
        withAnimation(Motion.snappy) { hovering = true }
    }

    /// The pointer inside the tile or its close badge, in window points.
    private func pointerInTileOrBadge() -> Bool {
        guard let view = anchor.view, let window = view.window else { return false }
        let tileRect = view.convert(view.bounds, to: nil)
        let p = window.mouseLocationOutsideOfEventStream
        if tileRect.contains(p) { return true }
        // Badge: 15pt square over the tile's top-right corner, overhanging 6pt up and right
        // when straddling, flush with the tile's top when tucked (window coords are y-up).
        let badgeY = badgeTucked ? tileRect.maxY - 15 : tileRect.maxY - 9
        return CGRect(x: tileRect.maxX - 9, y: badgeY, width: 15, height: 15).contains(p)
    }

    /// How far the close badge overhangs the tile's top and trailing edges — a nudge inwards
    /// from dead-on the corner, and exactly the rail's tile gap, so the overhang fills the gap
    /// without touching the tile above. The hover catcher covers exactly the badge's footprint.
    /// Shared with the rail row, which expands its frame by the same amount (see the body).
    static let badgeOverhang: CGFloat = 6
    /// The rail's scroll view clips at its top edge, which would slice the badge's upward
    /// overhang whenever the rail is scrolled. A tile near that edge tucks the badge flush with
    /// its own top edge instead (the trailing overhang never clips), so the box is only ever cut
    /// together with the tile itself, the way any scrolled content is.
    private var badgeTucked: Bool {
        guard let tileFrame else { return false }
        return tileFrame.minY < dragging.railListTop + Self.badgeOverhang
    }

    /// Keep the preview arrow below the close badge. A tucked badge sits 6pt lower, so it needs
    /// the bottom attachment; the regular badge clears at three-quarters down the row.
    private var previewAttachmentAnchor: PopoverAttachmentAnchor {
        .point(UnitPoint(x: 1, y: badgeTucked ? 1 : 0.75))
    }

    /// The tile around the icon: square, so a rail tab reads as an icon tile rather than a
    /// stretched rectangle.
    private var tile: CGFloat { TabDensity.compact.rowHeight }

    /// The icon inside the tile: a little over half the tile, Zen's proportion, which leaves
    /// the corners room for the hover close badge.
    private var iconSize: CGFloat { 22 }

    var body: some View {
        // The tile itself: the icon centred in a square, with the row's own hit area, tap and
        // hover claim. Only the badge takes the corner (an alignment on this stack would shove
        // the icon into the corner too, off-centre under the badge).
        let tileStack = ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                // With Liquid Glass on, only the active tile is drawn by the glass modifier.
                .fill(browser.liquidGlass(for: .activeTab) && selected
                    ? AnyShapeStyle(.clear)
                    : (selected ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(showHover ? 0.09 : 0))))
                .frame(width: tile, height: tile)
                .liquidGlass(browser.liquidGlass(for: .activeTab) && selected,
                             in: .rect(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 1.5, y: 1)
            ZStack {
                TabIcon(tab: tab, size: iconSize)
                    .opacity(tab.isLoading && tab.estimatedProgress < 0.5 ? 0.35 : 1)
                if tab.isLoading && tab.estimatedProgress < 0.5 {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        // An AppKit anchor covering the tile exactly, so the hover poller can convert the
        // tile's frame to window points. Never hit-tested.
        .overlay(alignment: .topLeading) {
            AnchorView(anchor: anchor)
                .frame(width: tile, height: tile)
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: { tileFrame = $0 }
        .onTapGesture { browser.select(tab) }
        .onHover { h in if h { claimHover() } }

        // The close badge straddles the tile's top-right corner, overhanging 6pt up and
        // trailing — but hit-testing clips at every ancestor's frame, so while the badge
        // overhung the tile's own frame only its inner corner was clickable and presses on
        // the glyph's outer half fell straight through (found by clicking a point grid across
        // the badge in SpikeBrowsa). The frame is therefore expanded by the overhang on those
        // two edges, tile kept at the bottom-leading, and the badge is positioned by alignment
        // inside it — no offset, so the button's hit area is exactly its drawn position. The
        // negative padding hands the extra room back to the layout: the rail's pitch, the
        // tile's position and every reported frame are unchanged.
        tileStack
            .frame(width: tile + Self.badgeOverhang, height: tile + Self.badgeOverhang, alignment: .bottomLeading)
            // The hover catcher is always mounted (never inside `if showHover`): reaching for
            // the badge used to drop the row's hover a moment before the badge's own hover
            // arrived, and since the badge only exists while hovered it was deleted mid-reach
            // and never came back. It covers exactly the badge's footprint; the top padding is
            // the tuck (below), keeping the catcher on the badge in both positions.
            .overlay(alignment: .topTrailing) {
                Color.clear
                    .frame(width: 15, height: 15)
                    .contentShape(.rect)
                    .onHover { h in if h { claimHover() } }
                    .padding(.top, badgeTucked ? Self.badgeOverhang : 0)
            }
            .overlay(alignment: .topTrailing) {
                if showHover {
                    Button { withAnimation(Motion.snappy) { tab.isPinned ? browser.offload(tab) : browser.close(tab) } } label: {
                        Image(systemName: tab.isPinned ? "minus" : "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .frame(width: 15, height: 15)
                            // A solid fill, not a blurred material: the material sampled whatever was
                            // behind each side of the badge — the tile, the gap above, the divider —
                            // so the box blended into the tile on one side and read as a different
                            // size on each side. Solid grey stands clear of both the rail and the
                            // tile in either appearance, and hides the tile's edge line under it.
                            .background(Color(nsColor: .systemGray), in: .rect(cornerRadius: 4.5, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.25), lineWidth: 0.5)
                            }
                            // The grey box is the button, not just the glyph: without an explicit
                            // shape SwiftUI hit-tests the image's narrower bounds, leaving the
                            // badge's lower-left (and other glyph-free) pixels dead.
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .help(tab.isPinned ? "Offload Tab" : Shortcuts.shared.help("Close Tab", .close))
                    .onHover { h in if h { claimHover() } }
                    // The tuck: when the rail's scroll clip would reach the badge's upward
                    // overhang, the badge sits flush with the tile's top instead. Padding
                    // rather than offset, so the hit area follows the drawn position.
                    .padding(.top, badgeTucked ? Self.badgeOverhang : 0)
                    .animation(Motion.snappy, value: badgeTucked)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.top, -Self.badgeOverhang)
            .padding(.trailing, -Self.badgeOverhang)
        // While hovered, poll the pointer against the tile ∪ badge rects and drop the hover
        // only after it has been continuously outside both. Enter/exit events can't be trusted
        // here: the badge overhangs the row's frame and the button occludes the catcher, so
        // event ordering used to clear the hover mid-reach and delete the badge under the
        // pointer. Same polling pattern as SidebarPeek.
        .task(id: hovering) {
            guard hovering else { return }
            var outsideSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, hovering else { return }
                if pointerInTileOrBadge() {
                    outsideSince = nil
                } else if let since = outsideSince, Date.now.timeIntervalSince(since) > 0.1 {
                    withAnimation(Motion.snappy) { hovering = false }
                    return
                } else if outsideSince == nil {
                    outsideSince = .now
                }
            }
        }
        .contextMenu { TabMenu(tab: tab, rename: nil) }
        // The tile has no room for a title, so the tooltip carries the tab's name.
        .help(tab.displayTitle.isEmpty ? (tab.url?.absoluteString ?? "New Tab") : tab.displayTitle)
        // Resting the pointer on the row previews the page, in a card beside the rail. Attach
        // below the close badge so the popover arrow never paints over the badge.
        .tabHoverPreview(tab: tab, browser: browser, arrowEdge: .trailing,
                         attachmentAnchor: previewAttachmentAnchor)
    }
}


/// Marks a tab that's in a call, so it's easy to find your way back. Green while the camera is on and
/// orange with just the microphone, the colours macOS uses for the same thing; grey when muted.
struct CallBadge: View {
    let call: TabCall
    /// A round dot (on a favourite tile) instead of the row capsule.
    var compact = false

    private var symbol: String {
        if call.camera { return "video.fill" }
        return call.microphone ? "mic.fill" : "mic.slash.fill"
    }

    private var fill: Color {
        if call.camera { return .green }
        return call.microphone ? .orange : Color(nsColor: .systemGray)
    }

    private var label: String {
        if call.camera { return "In a call, camera on" }
        return call.microphone ? "In a call, microphone on" : "In a call, muted"
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 7.5 : 9, weight: .bold))
            .foregroundStyle(.black.opacity(0.75))
            .frame(width: compact ? 15 : 22, height: compact ? 15 : 16)
            .background(fill, in: .capsule)
            .overlay { if compact { Capsule().strokeBorder(.background, lineWidth: 1.5) } }
            .contentTransition(.symbolEffect(.replace))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .help(label)
    }
}

struct TabMenu: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    /// Starts renaming the tab in place, where the menu's row can.
    var rename: (() -> Void)? = nil

    // Four groups, acting only on this tab: what it is, where it goes, what to do with its page,
    // and closing it.
    var body: some View {
        let offloadStatus = browser.library.offloadStatus(for: tab)
        if let rename {
            Button("Rename Tab…", systemImage: "pencil", action: rename)
        }
        if tab.customTitle != nil {
            Button("Use Page Title", systemImage: "arrow.uturn.backward") {
                tab.customTitle = nil
                browser.library.scheduleSave()
            }
        }
        if !tab.isPrivate {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab", systemImage: tab.isPinned ? "pin.slash" : "pin") {
                withAnimation(Motion.snappy) { browser.togglePinned(tab) }
            }
        }
        if let url = tab.url {
            Button(browser.isFavorite(url) ? "Already a Favourite" : "Add to Favourites", systemImage: "star") {
                withAnimation(Motion.snappy) { browser.addFavorite(url: url, title: tab.displayTitle) }
            }
            .disabled(browser.isFavorite(url))
        }
        Divider()
        MoveToMenu(tab: tab)
        Divider()
        if let url = tab.url {
            Button("Copy Link", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
            Button("Duplicate Tab", systemImage: "plus.square.on.square") {
                browser.newTab(url: url, in: browser.space(containing: tab), source: .link)
            }
        }
        SplitViewMenuItems(tab: tab)
        Button("Offload Tab", systemImage: "moon.zzz") {
            withAnimation(Motion.snappy) { browser.offload(tab) }
        }
        .disabled(offloadStatus != .ready)
        .help(offloadStatus.offloadHelp)
        Divider()
        if !tab.isPinned {
            Button("Close Other Tabs") { withAnimation(Motion.spring) { browser.closeOtherTabs(than: tab) } }
        }
        if tab.isPinned {
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                withAnimation(Motion.snappy) { browser.close(tab, removingPinned: true) }
            }
        } else {
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                withAnimation(Motion.snappy) { browser.close(tab) }
            }
        }
    }
}

/// Move to ›: everywhere a tab can go, in one place. A folder (pinning it if need be), out of the
/// one it's in, another space, or a window of its own.
private struct MoveToMenu: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab

    /// A window, named by the tab it shows, since windows have no names of their own.
    private static func name(of window: Browser) -> String {
        guard let shown = window.currentTab else { return "Window in \(window.currentSpace.name)" }
        let title = shown.title.isEmpty ? (shown.url?.host() ?? "Untitled") : shown.title
        return "Window Showing “\(title.count > 40 ? title.prefix(40) + "…" : title)”"
    }

    var body: some View {
        Menu("Move to", systemImage: "arrow.right.square") {
            if !tab.isPrivate, let space = browser.space(containing: tab), !space.isPrivate {
                let tree = space.pinnedTree
                // Live folders fill themselves, so they're not places to put a tab.
                let folders = space.ordinaryPinnedFolders
                let path = tab.isPinned ? PinnedOutline.path(of: tab.id, in: tree) ?? [] : []
                Button("New Folder", systemImage: "folder.badge.plus") {
                    withAnimation(Motion.snappy) { browser.newPinnedFolder(holding: tab) }
                }
                ForEach(folders) { entry in
                    Button(String(repeating: "    ", count: entry.path.count) + entry.folder.name, systemImage: "folder") {
                        withAnimation(Motion.snappy) {
                            browser.pin(tab, in: space, at: PinnedPlace(parent: entry.folder.id, index: .max))
                        }
                    }
                    .disabled(path.last == entry.folder.id)
                }
                if !path.isEmpty {
                    Button("Out of Folder", systemImage: "folder.badge.minus") {
                        // Out to the top level, just under the outermost folder it was in.
                        withAnimation(Motion.snappy) {
                            if let place = space.pinnedPlace(moving: tab.id, toFolder: nil) {
                                browser.pin(tab, in: space, at: place)
                            }
                        }
                    }
                }
                if browser.regularSpaces.count > 1 {
                    Divider()
                    ForEach(browser.regularSpaces.filter { $0.id != space.id }) { s in
                        Button(s.name, systemImage: s.symbol) { withAnimation(Motion.spring) { browser.move(tab, to: s) } }
                    }
                }
                Divider()
            }
            // Another open window, for a Today tab in the wrong one. Not when windows share tabs: it's in them all.
            if !browser.library.windowsShareTabs, !tab.isPinned, tab.favoriteID == nil {
                ForEach(browser.library.windows.filter { $0 !== browser }, id: \.id) { other in
                    Button(Self.name(of: other), systemImage: "macwindow") {
                        withAnimation(Motion.spring) { browser.move(tab, toWindow: other) }
                    }
                }
            }
            Button("New Window", systemImage: "macwindow.badge.plus") { browser.openInNewWindow(tab) }
        }
    }
}

// MARK: - Downloads

/// The sidebar's downloads button: a ring while files download. Opens Downloads in the right panel.
struct DownloadsButton: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    var body: some View {
        let running = browser.downloads.filter { $0.status == .running }
        let showing = browser.panel == "downloads"
        Button { browser.showPanel("downloads", toggles: true) } label: {
            ZStack {
                if !running.isEmpty {
                    Circle().stroke(.quaternary, lineWidth: 2)
                    Circle().trim(from: 0, to: running.map(\.progress).reduce(0, +) / Double(running.count))
                        .stroke(.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: "arrow.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .frame(width: 20, height: 20)
            .frame(width: 28, height: 26)
            .background(showing || hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(showing ? .primary : .secondary)
        .opacity(browser.downloads.isEmpty && !showing ? 0.5 : 1)
        .onHover { hovering = $0 }
        .help(Shortcuts.shared.help(showing ? "Hide Downloads" : "Downloads", .downloads))
    }
}

/// Lets a row dragged out of the list it sits in be dropped as a copy inside Browsa.
///
/// A list offers its rows to the rest of its own app as a move only. An upload box on a page asks for a
/// copy, so WebKit turned the drop down: the page showed its drop highlight and then got nothing. A file
/// dragged from Finder is offered as a copy, which is why that worked.
private struct DragsAsCopy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            (view as? NSTableView)?.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        }
    }
}

/// Downloads, as a panel tool beside the page: newest first, full height, with Finder actions.
struct DownloadsPanel: View {
    @Environment(Browser.self) private var browser
    @State private var selection: UUID?

    var body: some View {
        let downloads = browser.downloads
        VStack(spacing: 0) {
            if downloads.isEmpty {
                PanelEmptyState(title: "No Downloads", symbol: "arrow.down",
                                message: "Files you download and screenshots you take in Browsa appear here, newest first.") {
                    Button("Open Downloads Folder", systemImage: "folder", action: openFolder)
                        .foregroundStyle(.primary)
                        .font(.system(size: 13, weight: .medium))
                }
            } else {
                List(selection: $selection) {
                    ForEach(downloads.reversed()) { item in
                        DownloadRow(item: item).tag(item.id)
                            // A finished file drags out as the file itself: onto a page to upload it, or into another app.
                            // The drag carries the file's address, as a drag from Finder does. A page only gets a
                            // file from an address: `NSItemProvider(contentsOf:)` offers the contents alone, which a
                            // page sees arrive and then finds empty on the drop.
                            .itemProvider {
                                guard item.status == .finished, let url = item.fileURL else { return nil }
                                return NSItemProvider(object: url as NSURL)
                            }
                            .background(DragsAsCopy())
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onDeleteCommand { remove(selection) }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let item = downloads.first(where: { $0.id == id }) { menu(for: item) }
                } primaryAction: { ids in
                    if let id = ids.first, let item = downloads.first(where: { $0.id == id }) { open(item) }
                }
            }
            if !downloads.isEmpty {
                Divider().opacity(0.5)
                HStack {
                    Button("Open Downloads Folder", systemImage: "folder", action: openFolder)
                    Spacer()
                    Button("Clear") { browser.library.downloads.removeAll { $0.status != .running } }
                        .disabled(!downloads.contains { $0.status != .running })
                        .help("Remove finished downloads from the list. The files stay.")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .frame(height: 36)
            }
        }
    }

    private func openFolder() {
        if let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(dir)
        }
    }

    @ViewBuilder private func menu(for item: EngineDownload) -> some View {
        if item.status == .running {
            Button("Cancel Download", systemImage: "xmark") { item.cancel() }
        } else {
            Button("Open", systemImage: "arrow.up.forward.app") { open(item) }.disabled(item.status != .finished)
            Button("Show in Finder", systemImage: "folder") {
                if let url = item.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .disabled(item.fileURL == nil || item.status != .finished)
        }
        if let source = item.sourceURL {
            Button("Copy Download Address", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source.absoluteString, forType: .string)
            }
        }
        if item.status != .running {
            Divider()
            Button("Remove from List", systemImage: "minus.circle") { remove(item.id) }
        }
    }

    private func open(_ item: EngineDownload) {
        if let url = item.fileURL, item.status == .finished { NSWorkspace.shared.open(url) }
    }

    private func remove(_ id: UUID?) {
        guard let id else { return }
        browser.library.downloads.removeAll { $0.id == id && $0.status != .running }
    }
}

private struct DownloadRow: View {
    let item: EngineDownload

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: item.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .data))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.filename).lineLimit(1).truncationMode(.middle).foregroundStyle(.primary)
                switch item.status {
                case .running: ProgressView(value: item.progress).controlSize(.small)
                case .finished: Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .cancelled: Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                case .failed(let why): Text(why).font(.caption).foregroundStyle(.red).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if item.status == .running {
                Button { item.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Cancel")
            } else if let url = item.fileURL, item.status == .finished {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
            }
        }
        .padding(.vertical, 4)
    }

    /// "example.com · 2:14 PM", where the file came from and when.
    private var detail: String {
        let time = item.startedAt.formatted(date: .omitted, time: .shortened)
        guard let host = item.sourceURL?.host() else { return time }
        let short = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return "\(short) · \(time)"
    }
}
