import AppKit
import BrowserCore
import BrowserEngine
import Suggest
import ImagePlayground
import SwiftUI
import UniformTypeIdentifiers

/// An easel filling its tab: the canvas, with its tools floating at the foot.
struct EaselTabView: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    @State private var easel: Easel
    @State private var draws = false
    @State private var pen = EaselPen.pen
    /// What picking a colour goes back to from the eraser.
    @State private var ink = EaselPen.pen
    @State private var thickness: [EaselPen: Int] = [:]
    @State private var picksShape = false
    @State private var shapeOutline = false
    /// What was there when a sweep of the eraser began.
    @State private var erasing: EaselFile?
    @State private var color = 0
    @State private var stroke: [CGPoint] = []
    @State private var editing: UUID?
    /// Where the canvas was when a drag on the paper began.
    /// The frame being dragged over the paper, in the view, and what was chosen before it.
    @State private var marquee: CGRect?
    @State private var base: Set<UUID> = []
    /// What the next press on the canvas does, instead of choosing.
    private enum Mode: Equatable { case line, comment, stamp(String) }
    @State private var mode: Mode?
    @State private var newLine: (CGPoint, CGPoint)?
    @State private var showsWheel = false
    /// The middle of the sticker button, for the wheel over it.
    @State private var wheelX: CGFloat = 0
    @State private var showsMagic = false
    @State private var adds = false
    @State private var restyles = false
    @Environment(\.supportsImagePlayground) private var canRestyle
    static let space = "easel"
    @AppStorage(Easel.snapsKey) private var snaps = true
    @FocusState private var focused: Bool

    init(tab: BrowserTab) {
        self.tab = tab
        _easel = State(initialValue: Easel.with(EaselPage.id(tab.url) ?? UUID()))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Dots(scale: easel.scale, offset: easel.offset)
                .contentShape(.rect)
                .onTapGesture { p in
                    editing = nil; focused = true
                    // Inside a section you're on the paper, but a click there is about the section.
                    easel.deselect()
                    if let s = easel.section(at: easel.canvas(p)) { easel.select(easel.unit(s)) }
                }
                .gesture(picking)
            ZStack(alignment: .topLeading) {
                EaselLinks(easel: easel)
                ForEach(easel.cards) { item in EaselItemView(item: item, easel: easel, editing: $editing, enclose: enclose) }
            }
            .scaleEffect(easel.scale, anchor: .topLeading)
            .offset(easel.offset)
            .allowsHitTesting(!draws && mode == nil)
            ZStack(alignment: .topLeading) {
                if !draws, let item = selected, item.kind == .link { EaselLineEnds(link: item, easel: easel).id(item.id).transition(.opacity) }
                if !draws, let item = selected, item.kind != .link, item.kind != .comment { EaselSelection(item: item, easel: easel).id(item.id).transition(.opacity) }
                if !draws, !easel.picked.isEmpty { EaselPicked(easel: easel).transition(.opacity) }
            }
            .animation(Motion.quick, value: easel.chosen)
            if !easel.guides.isEmpty { EaselGuidesView(easel: easel) }
            if let r = marquee {
                Rectangle().fill(Color.accentColor.opacity(0.12)).overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1))
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).allowsHitTesting(false)
            }
            if let mode {
                Color.clear.contentShape(.rect).gesture(placing(mode))
                    .pointerStyle(pointer(mode))
                if let (a, b) = newLine {
                    let l = Easel.line(from: CGRect(origin: a, size: .zero), to: CGRect(origin: b, size: .zero))
                    l.view(Color.accentColor, width: 2).allowsHitTesting(false)
                }
            }
            if draws {
                Color.clear.contentShape(.rect).gesture(drawing)
                    .pointerStyle(EaselCursor.style(pen, color: color, width: pen == .eraser ? penWidth : penWidth * easel.scale))
                if pen != .eraser {
                    Path { p in p.addLines(stroke) }
                        .stroke(EaselColor.of(color), style: EaselPen.style(penWidth * easel.scale, marker: pen == .marker))
                        .opacity(pen == .marker ? EaselPen.markerOpacity : 1).allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay { EaselPointers(easel: easel) }
        // Not clipped here: the page's card already is, and a second clip makes SwiftUI drop the fill and outline of
        // whatever crosses the edge.
        .onContinuousHover { phase in
            guard let live = easel.live else { return }
            if case .active(let p) = phase { live.point(at: easel.canvas(p), selection: easel.selection) } else { live.point(at: nil, selection: easel.selection) }
        }
        .background { input }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            easel.viewSize = size
            if easel.isFitted { easel.zoomToFit() }
        }
        .overlay(alignment: .center) {
            if easel.file.items.isEmpty, stroke.isEmpty {
                VStack(spacing: 22) {
                    VStack(spacing: 6) {
                        Text("An empty easel").font(.system(size: 17, weight: .semibold))
                        Text("Drop in anything, or start from one of these.").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    EaselTemplates(easel: easel)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if !draws, !easel.isDragging, let item = selected, [.text, .note, .shape].contains(item.kind) {
                    EaselTextBar(item: item, easel: easel).transition(.scale(scale: 0.94).combined(with: .opacity)).position(barPlace(item.box, width: EaselTextBar.width(item.kind)))
                }
                if !draws, !easel.isDragging, let item = selected, item.kind == .table {
                    EaselTableBar(item: item, easel: easel).transition(.scale(scale: 0.94).combined(with: .opacity)).position(barPlace(item.box, width: EaselTableBar.width))
                }
                if !draws, let item = selected, item.kind == .link, let r = lineBox(item) {
                    EaselLineBar(link: item, easel: easel).id(item.id).transition(.scale(scale: 0.94).combined(with: .opacity)).position(barPlace(r.insetBy(dx: 0, dy: -8), width: EaselLineBar.width))
                }
                // Not while you're still choosing.
                if !draws, !easel.isDragging, marquee == nil, !easel.picked.isEmpty, let r = EaselPicked.around(easel.chosenItems) {
                    EaselPickBar(easel: easel) { enclose(easel.chosen) }.transition(.scale(scale: 0.94).combined(with: .opacity)).position(barPlace(r.insetBy(dx: 0, dy: -8), width: EaselPickBar.width))
                }
            }
            // It glides from one thing to the next, and keeps up with the one being dragged.
            .animation(Motion.smooth, value: easel.chosen).animation(Motion.smooth, value: marquee == nil).animation(Motion.quick, value: easel.isDragging)
        }
        // The pen's pointer stops at what floats over the canvas.
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                title
                ShareEasel(easel: easel).disabled(easel.file.items.isEmpty).glassEffect(.regular, in: .circle)
                HStack(spacing: 0) {
                    step("arrow.uturn.backward", "Undo", easel.canUndo) { easel.undoStep() }
                    step("arrow.uturn.forward", "Redo", easel.canRedo) { easel.redoStep() }
                }
                .glassEffect(.regular, in: .capsule)
            }
            .pointerStyle(.default).padding(14)
        }
        .overlay(alignment: .topTrailing) { HStack(spacing: 8) { magic; EaselPeople(easel: easel); EaselShelfButton() }.pointerStyle(.default).padding(14) }
        // The tools at the left and the zoom at the right; what goes with a tool is an island of its own between them,
        // or over them when there's no room.
        .overlay(alignment: .bottom) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { tools; Spacer(minLength: 0); island; Spacer(minLength: 0); zoomControls }
                VStack(spacing: 10) { island; HStack(spacing: 10) { tools; Spacer(minLength: 0); zoomControls } }
            }
            .animation(Motion.smooth, value: [draws, canColour, selected?.kind == .drawing])
            .pointerStyle(.default).padding(18)
        }
        .overlay(alignment: .bottomLeading) {
            if showsWheel {
                EaselStampWheel { name in withAnimation(Motion.snappy) { showsWheel = false; mode = .stamp(name) } }
                    .pointerStyle(.default).transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    .offset(x: max(12, wheelX - EaselStampWheel.size / 2 - 8), y: -72)
            }
        }
        .coordinateSpace(.named(Self.space))
        .confirmationDialog("Add the document, or a link to it?", isPresented: Binding { easel.asked != nil } set: { if !$0 { easel.asked = nil } }) {
            Button("Add the Document") { easel.takeAsked(asLinks: false, browser: browser) }
            Button("Add a Link") { easel.takeAsked(asLinks: true, browser: browser) }
            Button("Cancel", role: .cancel) { easel.asked = nil }
        } message: { Text("The document is copied into the easel. A link opens the file where it is on this Mac.") }
        .modifier(Restyle(isOn: $restyles, easel: easel))
        .onChange(of: draws) { focused = true; if !draws { stroke = []; endErasing() } }
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear {
            easel.say = { [weak browser] in browser?.showToast($0) }
            easel.refreshOld(browser: browser)
            // The keyboard is the canvas's, not the name's, until you click there.
            focused = true
        }
        .onDisappear { easel.save() }
        .onChange(of: easel.file.title) {
            tab.title = easel.file.title.isEmpty ? String(localized: "New Easel") : easel.file.title
            browser.library.scheduleSave()
        }
        // An address dragged in from a page or the sidebar, or files from the Finder.
        .dropDestination(for: URL.self) { urls, p in
            easel.take(urls, at: easel.canvas(p), browser: browser)
            return !urls.isEmpty
        }
    }

    /// Scrolling, zooming and keys, for the whole canvas.
    private var input: EaselInput {
        EaselInput(isActive: { browser.commandBar == nil && browser.nsWindow?.attachedSheet == nil }, pan: { (d: CGSize) in
            easel.isFitted = false
            easel.offset.width += d.width; easel.offset.height += d.height
        }, zoom: { (factor: CGFloat, p: CGPoint) in easel.isFitted = false; easel.zoom(to: easel.scale * factor, at: p) },
           key: { (e: NSEvent) in browser.currentTab?.id == tab.id && editing == nil && press(e) })
    }

    /// Taken at the window, so they work whatever was clicked last. False leaves the key to whoever else wants it.
    private func press(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift]), chosen = easel.chosen
        if mods.isEmpty {
            switch e.specialKey {
            case .delete?, .backspace?, .deleteForward?:
                guard !chosen.isEmpty else { return false }
                withAnimation(Motion.snappy) { easel.remove(chosen) }
            default:
                guard e.keyCode == 53, draws || mode != nil || showsWheel || !chosen.isEmpty else { return false }
                if showsWheel || mode != nil { withAnimation(Motion.snappy) { showsWheel = false; mode = nil } } else { draws = false; easel.deselect() }
            }
            return true
        }
        guard mods == .command || mods == [.command, .shift] else { return false }
        return withAnimation(Motion.snappy) {
            switch (e.charactersIgnoringModifiers?.lowercased(), mods.contains(.shift)) {
            case ("z", false): easel.undoStep()
            case ("z", true): easel.redoStep()
            case ("c", false): guard !chosen.isEmpty else { return false }; easel.copy(chosen)
            case ("x", false): guard !chosen.isEmpty else { return false }; easel.copy(chosen); easel.remove(chosen, withContents: true)
            case ("v", false): easel.paste(browser: browser)
            case ("d", false): guard !chosen.isEmpty else { return false }; easel.duplicate(chosen)
            case ("a", false): guard !draws, !easel.file.items.isEmpty else { return false }; easel.select(Set(easel.cards.map(\.id)))
            case ("g", false): guard chosen.count > 1 else { return false }; easel.group()
            case ("g", true): guard easel.isGrouped else { return false }; easel.ungroup()
            default: return false
            }
            return true
        }
    }

    private var title: some View {
        TextField("Untitled Easel", text: $easel.file.title)
            .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
            .frame(width: 220).padding(.horizontal, 14).frame(height: 32).glassEffect(.regular, in: .capsule)
    }

    /// Above what's selected, below it when there's no room, and always whole.
    private func barPlace(_ box: CGRect, width: CGFloat) -> CGPoint {
        // Below, it leaves room for the handle that turns it.
        let top = box.minY * easel.scale + easel.offset.height, bottom = box.maxY * easel.scale + easel.offset.height + 26
        let half = width / 2 + 12, size = easel.viewSize
        let x = box.midX * easel.scale + easel.offset.width
        let y = top > 84 ? top - 32 : bottom + 32
        return CGPoint(x: min(max(x, half), max(half, size.width - half)), y: min(max(y, 76), max(76, size.height - 92)))
    }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            tool("minus", "Zoom Out") { easel.isFitted = false; withAnimation(Motion.snappy) { easel.zoom(to: easel.scale / 1.25) } }
            Menu {
                Button("Zoom to Fit") { withAnimation(Motion.snappy) { easel.zoomToFit() } }
                Toggle("Snap to Objects", isOn: $snaps)
                Divider()
                ForEach([50, 100, 200], id: \.self) { n in
                    Button { easel.isFitted = false; withAnimation(Motion.snappy) { easel.zoom(to: CGFloat(n) / 100) } } label: { Text(n, format: .percent) }
                }
            } label: {
                Text(Int((easel.scale * 100).rounded()), format: .percent).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .frame(width: 48, height: 30).modifier(BarHover())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Zoom")
            tool("plus", "Zoom In") { easel.isFitted = false; withAnimation(Motion.snappy) { easel.zoom(to: easel.scale * 1.25) } }
        }
        .padding(.horizontal, 6).frame(height: 42).glassEffect(.regular, in: .capsule)
    }

    /// Dragging over the paper chooses what's there; with ⇧ it adds to what was chosen.
    private var picking: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if marquee == nil { base = NSEvent.modifierFlags.contains(.shift) ? easel.chosen : []; editing = nil; focused = true }
                let a = v.startLocation, b = v.location
                let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                marquee = r
                easel.pick(in: CGRect(origin: easel.canvas(r.origin), size: CGSize(width: r.width / easel.scale, height: r.height / easel.scale)), adding: base)
            }
            .onEnded { _ in marquee = nil; base = [] }
    }

    /// What you reach for all the time; the rest is behind the +.
    private var tools: some View {
        HStack(spacing: 2) {
            Button { add(.note, CGSize(width: 200, height: 160)) } label: { StickyNote(size: 16).frame(width: 32, height: 30).modifier(BarHover()) }
                .buttonStyle(.plain).help("Add a Note").accessibilityLabel(Text("Add a Note"))
            tool("textformat", "Add Text") { add(.text, CGSize(width: 280, height: 48)) }
            tool("square.on.circle", "Add a Shape", isOn: picksShape) { stop(); picksShape.toggle() }
                .popover(isPresented: $picksShape, arrowEdge: .top) {
                    EaselShapePicker(color: color, isOutline: shapeOutline) { picksShape = false; add($0) } recolor: { i, _ in color = i } setOutline: { shapeOutline = $0 }
                }
            tool("scribble", "Draw", isOn: draws) { let on = !draws; stop(); withAnimation(Motion.smooth) { draws = on }; easel.deselect() }
            tool("point.topleft.down.to.point.bottomright.curvepath", "Draw a Line", isOn: mode == .line) { let on = mode != .line; stop(); if on { mode = .line; easel.deselect() } }
            tool("face.smiling", "Stickers", isOn: showsWheel || isStamping) { let on = !showsWheel && !isStamping; stop(); easel.deselect(); withAnimation(Motion.bouncy) { showsWheel = on } }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).midX } action: { wheelX = $0 }
            tool("text.bubble", "Add a Comment", isOn: mode == .comment) { let on = mode != .comment; stop(); if on { mode = .comment; easel.deselect() } }
            tool("plus", "More", isOn: adds) { let on = !adds; stop(); adds = on }
                .popover(isPresented: $adds, arrowEdge: .top) {
                    EaselAdder(tabs: browser.currentSpace.allTabs.filter { !$0.isPrivate && $0.url?.scheme?.hasPrefix("http") == true }) { t in
                        adds = false
                        if let u = t.url { easel.addPage(u, title: t.displayTitle, browser: browser) }
                    } add: { what in
                        adds = false
                        switch what {
                        case .picture: chooseFiles(.image)
                        case .file: chooseFiles(nil)
                        case .todo: add(.todo, CGSize(width: 240, height: 44))
                        case .table: addTable()
                        case .column: add(.column, CGSize(width: Easel.columnWidth, height: 120))
                        case .section: add(.section, CGSize(width: 480, height: 320))
                        case .easel: withAnimation(Motion.snappy) { easel.addBoard(color: color) }
                        case .page: break
                        }
                    }
                }
        }
        .padding(.horizontal, 6).frame(height: 42).glassEffect(.regular, in: .capsule)
    }

    /// What Apple's model on this Mac can do with what's on the easel, only while Smart Folders lets Browsa use it.
    @ViewBuilder private var magic: some View {
        if SmartFolders.shared.isOn {
            Button { stop(); showsMagic.toggle() } label: {
                Image(systemName: "sparkles").font(.system(size: 14)).symbolEffect(.pulse, isActive: easel.isSorting)
                    .frame(width: 32, height: 32).modifier(BarHover(isOn: showsMagic || easel.isSorting)).clipShape(.circle)
            }
            .buttonStyle(.plain).glassEffect(.regular, in: .circle).help("AI").accessibilityLabel(Text("AI"))
            .popover(isPresented: $showsMagic, arrowEdge: .bottom) {
                EaselMagicMenu(easel: easel, canRestyle: canRestyle) { what, words in
                    showsMagic = false
                    if what == .restyle { restyles = true } else { Task { await easel.perform(what, words, browser: browser) } }
                }
            }
        }
    }

    /// The pens and how thick they are, and the colours, while there's something to use them on.
    @ViewBuilder private var island: some View {
        let thick = draws || selected?.kind == .drawing
        if draws || canColour {
            HStack(spacing: 4) {
                if draws {
                    ForEach(EaselPen.allCases, id: \.self) { p in
                        tool(p.symbol, p.name, isOn: pen == p) { withAnimation(Motion.snappy) { pen = p }; if p != .eraser { ink = p } }
                    }
                    Divider().frame(height: 18).padding(.horizontal, 4)
                }
                if thick {
                    ForEach(0..<4, id: \.self) { i in BarThickness(index: i, isPicked: i == shownThickness) { pickThickness(i) } }
                    Divider().frame(height: 18).padding(.horizontal, 4)
                }
                EaselColorRow(shown: shownColor) { pick($0, isDone: $1) }
            }
            .padding(.horizontal, 8).frame(height: 42).glassEffect(.regular, in: .capsule)
            .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
        }
    }

    private func addTable() {
        stop()
        withAnimation(Motion.snappy) { easel.addTable(Array(repeating: ["", "", ""], count: 4), color: color) }
        editing = easel.selection
    }

    /// Back to choosing.
    private func stop() { draws = false; mode = nil; showsWheel = false; editing = nil }
    private var isStamping: Bool { if case .stamp = mode { true } else { false } }

    private func pointer(_ m: Mode) -> PointerStyle {
        switch m { case .line, .comment: .rectSelection; case .stamp(let s): EaselStamp.pointer(s, width: EaselStamp.size * easel.scale) }
    }

    private func placing(_ m: Mode) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in if !focused { focused = true }; if m == .line, hypot(v.translation.width, v.translation.height) > 3 { newLine = (v.startLocation, v.location) } }
            .onEnded { v in
                newLine = nil
                let p = easel.canvas(v.location)
                switch m {
                case .line:
                    guard hypot(v.translation.width, v.translation.height) > 8 else { return }
                    withAnimation(Motion.snappy) { easel.drawLine(from: easel.canvas(v.startLocation), to: p, ink: nil) }
                    mode = nil
                case .comment:
                    mode = nil
                    let s = EaselComment.size
                    // Its tip is where you pressed.
                    easel.add(EaselItem(kind: .comment, x: p.x, y: p.y - s, w: s, h: s, color: Int(EaselLive.me.uuid.0) % EaselColor.all.count, by: EaselLive.me))
                    editing = easel.selection
                case .stamp(let name):
                    let s = EaselStamp.size
                    withAnimation(Motion.bouncy) { easel.add(EaselItem(kind: .stamp, x: p.x - s / 2, y: p.y - s / 2, w: s, h: s, text: name)) }
                    // Ready for the next one.
                    easel.deselect()
                }
            }
    }

    private func lineBox(_ l: EaselItem) -> CGRect? {
        let frames = Dictionary(easel.cards.map { ($0.id, $0.box) }) { a, _ in a }
        guard let a = l.end(0, frames), let b = l.end(1, frames) else { return nil }
        return Easel.line(l, from: a, to: b).line.boundingRect
    }

    private func step(_ symbol: String, _ help: LocalizedStringKey, _ isOn: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.snappy) { action() } } label: { Image(systemName: symbol).font(.system(size: 13)).opacity(isOn ? 1 : 0.35).frame(width: 34, height: 32).modifier(BarHover()) }
            .buttonStyle(.plain).disabled(!isOn).help(Text(help)).accessibilityLabel(Text(help))
    }

    private var selected: EaselItem? { easel.file.items.first { $0.id == easel.selection } }
    private var coloured: [EaselItem] { easel.chosenItems.filter { [.note, .text, .drawing, .todo, .column, .board, .shape, .section, .table, .link].contains($0.kind) } }
    private var canColour: Bool { !coloured.isEmpty }
    private var shownColor: Int? { draws ? (pen == .eraser ? nil : color) : of(coloured.map { $0.kind == .text ? $0.style?.color : $0.kind == .link ? $0.ink : $0.color }) }
    /// The one they all have.
    private func of(_ all: [Int?]) -> Int? { all.first.flatMap { c in all.allSatisfy { $0 == c } ? c : nil } }

    private var penWidth: Double { pen.widths[thickness[pen] ?? 1] }
    /// The one in use, or the selected drawing's.
    private var shownThickness: Int? {
        if draws { return thickness[pen] ?? 1 }
        return selected.flatMap { EaselPen.widths(of: $0).firstIndex(of: $0.lineWidth) }
    }

    private func pickThickness(_ i: Int) {
        if draws { withAnimation(Motion.snappy) { thickness[pen] = i }; return }
        guard let s = selected, s.kind == .drawing else { return }
        easel.change { f in if let k = f.items.firstIndex(where: { $0.id == s.id }) { f.items[k].line = EaselPen.widths(of: s)[i] } }
    }

    private func chooseFiles(_ only: UTType?) {
        stop()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        if let only { panel.allowedContentTypes = [only] }
        panel.begin { if $0 == .OK { easel.take(panel.urls, at: nil, browser: browser) } }
    }

    private func icon(_ symbol: String, isOn: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).frame(width: 32, height: 30)
            .modifier(BarHover(isOn: isOn))
    }

    private func tool(_ symbol: String, _ help: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol, isOn: isOn) }.buttonStyle(.plain).help(Text(help)).accessibilityLabel(Text(help)).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func pick(_ i: Int, isDone: Bool) {
        color = i
        if draws, pen == .eraser { withAnimation(Motion.snappy) { pen = ink } }
        let these = Set(coloured.map(\.id))
        guard !draws, !these.isEmpty else { return }
        easel.change(these, isDone: isDone) { item in
            if item.kind == .text { var st = item.style ?? .init(for: .text); st.color = i; item.style = st } else if item.kind == .link { item.ink = i } else { item.color = i }
        }
    }

    private func add(_ kind: EaselItem.Kind, _ size: CGSize) {
        stop()
        let f = easel.place(size)
        let item = EaselItem(kind: kind, x: f.minX, y: f.minY, w: f.width, h: f.height, color: color)
        withAnimation(Motion.snappy) { easel.add(item) }
        editing = item.id
    }

    private var drawing: some Gesture {
        // From the press itself, so a click makes a dot, or erases where it is.
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if !focused { focused = true }
                if pen == .eraser {
                    if erasing == nil { erasing = easel.file }
                    easel.erase(from: easel.canvas(stroke.last ?? g.location), to: easel.canvas(g.location), radius: penWidth / 2 / easel.scale)
                    stroke = [g.location]
                } else if stroke.last != g.location { stroke.append(g.location) }
            }
            .onEnded { _ in
                defer { stroke = [] }
                if pen == .eraser { endErasing(); return }
                if stroke.count == 1 { stroke.append(CGPoint(x: stroke[0].x + 0.1, y: stroke[0].y)) }
                guard let item = EaselItem(drawing: stroke.map(easel.canvas), color: color, line: penWidth, marker: pen == .marker) else { return }
                easel.add(item)
                easel.selection = nil
            }
    }

    /// Selected, not being typed in: that's a double-click.
    private func add(_ shape: EaselShape) {
        stop()
        let f = easel.place(shape.size)
        withAnimation(Motion.snappy) { easel.add(EaselItem(kind: .shape, x: f.minX, y: f.minY, w: f.width, h: f.height, color: color, shape: shape, isOutline: shapeOutline ? true : nil)) }
    }

    private func enclose(_ ids: Set<UUID>) { editing = easel.enclose(ids, color: color) }

    private func endErasing() {
        if let erasing, erasing != easel.file { easel.registerUndo(erasing) }
        erasing = nil
    }
}

/// A sticky note: square, with its corner folded up. An outline as other icons are, or in the colour of its paper.
struct StickyNote: View {
    var size: CGFloat = 16
    var paper: Color?

    var body: some View {
        Canvas { ctx, s in
            let line = s.width * 0.085, r = CGRect(origin: .zero, size: s).insetBy(dx: line / 2 + 0.5, dy: line / 2 + 0.5), fold = r.width * 0.36, c = r.width * 0.16
            var sheet = Path()
            sheet.move(to: CGPoint(x: r.maxX - fold, y: r.maxY))
            sheet.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: c)
            sheet.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: c)
            sheet.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: c)
            sheet.addLine(to: CGPoint(x: r.maxX, y: r.maxY - fold))
            sheet.closeSubpath()
            var corner = Path()
            corner.move(to: CGPoint(x: r.maxX, y: r.maxY - fold))
            corner.addArc(tangent1End: CGPoint(x: r.maxX - fold, y: r.maxY - fold), tangent2End: CGPoint(x: r.maxX - fold, y: r.maxY), radius: c * 0.6)
            corner.addLine(to: CGPoint(x: r.maxX - fold, y: r.maxY))
            if let paper {
                ctx.fill(sheet, with: .color(paper.mix(with: .white, by: 0.35)))
                corner.closeSubpath()
                ctx.fill(corner, with: .color(paper.mix(with: .black, by: 0.18)))
            } else {
                let style = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
                ctx.stroke(sheet, with: .foreground, style: style)
                ctx.stroke(corner, with: .foreground, style: style)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Lit under the pointer, in the shape of the bar it's in. Nothing moves.
struct BarHover: ViewModifier {
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            // A plain colour: glass dims `.primary` until you can hardly see it.
            .background(Color.primary.opacity(isOn ? (hovering ? 0.38 : 0.3) : hovering && isEnabled ? 0.22 : 0), in: .capsule)
            .contentShape(.capsule)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

/// A colour in the bar. It grows a little under the pointer, inside a place that stays the same size.
struct BarSwatch: View {
    let index: Int
    let isPicked: Bool
    let pick: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: pick) {
            Circle().fill(EaselColor.of(index)).frame(width: 14, height: 14)
                // Black and white would be lost on a bar of their own colour.
                .overlay { if index >= EaselColor.all.count { Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.75) } }
                .overlay { if isPicked { Circle().strokeBorder(.primary.opacity(0.7), lineWidth: 2).padding(-3) } }
                .scaleEffect(hovering && !isPicked && !Motion.reduced ? 1.4 : 1)
                .frame(width: 24, height: 30).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(Text(verbatim: EaselColor.name(index))).accessibilityLabel(Text(verbatim: EaselColor.name(index))).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// The dotted paper, without edges. Further out there are fewer dots, so it never turns grey.
private struct Dots: View {
    let scale: CGFloat
    let offset: CGSize
    var body: some View {
        Canvas { ctx, size in
            var step = 24 * scale
            while step < 16 { step *= 2 }
            while step > 48 { step /= 2 }
            var p = Path()
            let x0 = offset.width.truncatingRemainder(dividingBy: step) - step, y0 = offset.height.truncatingRemainder(dividingBy: step) - step
            for x in stride(from: x0, to: size.width, by: step) { for y in stride(from: y0, to: size.height, by: step) { p.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5)) } }
            ctx.fill(p, with: .color(.primary.opacity(0.12)))
        }
    }
}

/// Two fingers move the canvas, a pinch zooms at the pointer. So does ⌘ with scrolling, and a mouse's wheel, as on
/// other whiteboards.
private struct EaselInput: NSViewRepresentable {
    let isActive: () -> Bool
    let pan: (CGSize) -> Void
    let zoom: (CGFloat, CGPoint) -> Void
    let key: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.input = self }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var input: EaselInput?
        private var monitor: Any?
        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .keyDown, .otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) == true } ? nil : event
            }
        }

        /// Where the wheel is held.
        private var held: CGPoint?
        private func letGo() { if held != nil { held = nil; NSCursor.pop() } }

        func stop() { letGo(); if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }

        private func take(_ e: NSEvent) -> Bool {
            guard let input, e.window === window, window?.attachedSheet == nil, !isHiddenOrHasHiddenAncestor, input.isActive() else { return false }
            if e.type == .keyDown {
                // Not while typing, and not when a page beside it in Split View has the keyboard.
                let on = window?.firstResponder
                if on is NSText || on is NSTextInputClient { return false }
                return input.key(e)
            }
            let p = convert(e.locationInWindow, from: nil)
            // The wheel held down takes hold of the paper, also past its edge.
            switch e.type {
            case .otherMouseDown:
                guard bounds.contains(p), e.buttonNumber < 3 else { return false }
                held = p; NSCursor.closedHand.push()
                return true
            case .otherMouseDragged:
                guard let from = held else { return false }
                held = p; input.pan(CGSize(width: p.x - from.x, height: p.y - from.y))
                return true
            case .otherMouseUp:
                guard held != nil else { return false }
                letGo()
                return true
            default: break
            }
            guard bounds.contains(p) else { return false }
            if e.type == .magnify { input.zoom(1 + e.magnification, p); return true }
            if e.modifierFlags.contains(.command) {
                let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 100 : e.scrollingDeltaY / 10
                input.zoom(exp(min(max(d, -0.5), 0.5)), p)
            } else {
                // A wheel counts in lines.
                let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 16
                input.pan(CGSize(width: e.scrollingDeltaX * k, height: e.scrollingDeltaY * k))
            }
            return true
        }
    }
}

/// Copy, save or send it as a picture, or save a PDF.
private struct ShareEasel: View {
    @Environment(Browser.self) private var browser
    let easel: Easel
    @State private var anchor = PopupAnchor()

    var body: some View {
        Menu {
            Button("Copy Picture", systemImage: "doc.on.doc") {
                guard let image = easel.rendered() else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
                browser.showToast(String(localized: "Copied"))
            }
            Button("Save Picture", systemImage: "arrow.down.to.line") {
                guard let tiff = easel.rendered()?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                browser.library.saveScreenshot(png, fileExtension: "png", sourceURL: nil, in: browser)
            }
            Button("Save PDF…", systemImage: "doc.richtext") {
                guard let data = easel.pdf() else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.pdf]
                panel.nameFieldStringValue = easel.file.title.isEmpty ? String(localized: "Untitled Easel") : easel.file.title.replacing("/", with: "-")
                panel.begin { r in
                    guard r == .OK, let to = panel.url else { return }
                    if (try? data.write(to: to, options: .atomic)) == nil { browser.showToast(String(localized: "Couldn’t save the PDF")) }
                }
            }
            Menu("Export to", systemImage: "arrow.up.forward.app") {
                ForEach(EaselExport.allCases) { app in Button { easel.export(to: app, browser: browser) } label: { Text(verbatim: app.name) } }
            }
            Button("Share…", systemImage: "square.and.arrow.up") {
                guard let image = easel.rendered(), let view = anchor.view else { return }
                NSSharingServicePicker(items: [image]).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
            }
            Divider()
            Menu("Keep Easels In", systemImage: "externaldrive.badge.icloud") { EaselPlaceMenu(browser: browser) }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 14))
                // Its box is heavier than its arrow, so the middle by measure looks low.
                .offset(y: -1.5).frame(width: 32, height: 32).modifier(BarHover())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .background(AnchorView(anchor: anchor))
        .help("Share").accessibilityLabel(Text("Share"))
    }
}

/// One thing on the canvas: drag to move, the corner to resize.
private struct EaselItemView: View {
    @Environment(Browser.self) private var browser
    let item: EaselItem
    let easel: Easel
    @Binding var editing: UUID?
    let enclose: (Set<UUID>) -> Void
    @State private var before: EaselFile?
    /// ⇧ on one that was already chosen: a click takes it out again.
    @State private var leaves = false
    /// Where everything that moves along was.
    @State private var start: [UUID: CGRect] = [:]
    /// Around all of those.
    @State private var startBox = CGRect.null
    @State private var isMoving = false
    @State private var hovering = false
    private var isSelected: Bool { easel.selection == item.id }

    var body: some View {
        EaselItemContent(item: item, easel: easel, isEditing: Binding { editing == item.id } set: { if !$0, editing == item.id { editing = nil } })
            .frame(width: item.w, height: item.h)
            .overlay(alignment: .topTrailing) {
                if hovering || isSelected, item.kind == .file, item.file?.hasSuffix(".pdf") == true, easel.isOwn(item.id) {
                    HStack(spacing: 2) {
                        PanelIconButton(symbol: "chevron.up", help: String(localized: "Previous Page"), size: 11) { easel.turnPage(item, by: -1) }
                        PanelIconButton(symbol: "chevron.down", help: String(localized: "Next Page"), size: 11) { easel.turnPage(item, by: 1) }
                    }
                    .padding(3).glassEffect(.regular, in: .capsule).padding(8)
                }
                if hovering || isSelected, item.kind == .page {
                    HStack(spacing: 2) {
                        PanelIconButton(symbol: "arrow.clockwise", help: String(localized: "Update"), size: 11) { easel.refresh(item.id, browser: browser) }
                        PanelIconButton(symbol: "arrow.up.forward", help: String(localized: "Open Page"), size: 11) { open() }
                    }
                    .padding(3).glassEffect(.regular, in: .capsule).padding(8)
                }
            }
            // A level line has next to no height of its own to click on.
            .contentShape(item.kind == .section ? AnyShape(EaselSectionShape()) : item.kind == .shape ? AnyShape((item.shape ?? .square).outline)
                          : AnyShape(Rectangle().inset(by: item.kind == .drawing ? -max(item.lineWidth, 12) / 2 : 0)), eoFill: item.kind == .section)
            .onHover { hovering = $0 }
            .gesture(clickOrMove)
            .contextMenu { menu.labelStyle(.titleAndIcon) }
            .rotationEffect(.degrees(item.turned))
            .position(x: item.x + item.w / 2, y: item.y + item.h / 2)
            .zIndex([.comment, .stamp].contains(item.kind) ? 2 : isMoving && item.kind.isStacked ? 1 : 0)
    }

    private func open() { if let u = item.url { browser.newTab(url: u, in: browser.currentSpace, source: .link) } }

    @ViewBuilder private var menu: some View {
        if [.note, .drawing, .todo, .column, .board, .shape, .section, .table].contains(item.kind) {
            Picker("Colour", selection: Binding { item.color } set: { c in easel.change { f in if let i = f.items.firstIndex(where: { $0.id == item.id }) { f.items[i].color = c } } }) {
                ForEach(EaselColor.choices, id: \.self) { i in
                    Image(nsImage: EaselColor.swatch(i)).accessibilityLabel(Text(verbatim: EaselColor.name(i))).tag(i)
                }
            }
            .pickerStyle(.palette).paletteSelectionEffect(.custom)
            Divider()
        }
        if item.kind == .page {
            Button("Open Page", systemImage: "arrow.up.forward") { open() }
            Button("Update", systemImage: "arrow.clockwise") { easel.refresh(item.id, browser: browser) }
            Divider()
        }
        if item.kind == .file || item.kind == .board { Button("Open", systemImage: "arrow.up.forward", action: openInside); Divider() }
        if [.note, .text, .todo, .column, .shape, .section, .table].contains(item.kind) {
            Button("Edit", systemImage: "pencil") { easel.selection = item.id; editing = item.id }
        }
        if item.kind != .link {
            Button("Copy", systemImage: "doc.on.doc") { easel.copy(these) }
            Button("Cut", systemImage: "scissors") { easel.copy(these); withAnimation(Motion.snappy) { easel.remove(these, withContents: true) } }
        }
        Button("Duplicate", systemImage: "plus.square.on.square") { withAnimation(Motion.snappy) { easel.duplicate(these) } }
        if easel.chosen.count > 1, easel.chosen.contains(item.id) {
            if easel.isGrouped { Button("Ungroup", systemImage: "rectangle.3.group") { easel.ungroup() } } else { Button("Group", systemImage: "rectangle.3.group") { easel.group() } }
        }
        Button("Enclose in a Section", systemImage: "rectangle.dashed") { withAnimation(Motion.snappy) { enclose(these) } }
        Button("Bring to Front", systemImage: "square.3.layers.3d.top.filled") { easel.bringForward(item.id) }
        Button("Send to Back", systemImage: "square.3.layers.3d.bottom.filled") { easel.sendBack(item.id) }
        Divider()
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(Motion.snappy) { easel.remove(these) } }
    }

    /// A menu on one of several is about all of them.
    private var these: Set<UUID> { easel.chosen.contains(item.id) ? easel.chosen : easel.unit(item.id) }

    private func begin() {
        guard before == nil else { return }
        before = easel.file
        let unit = easel.unit(item.id), had = easel.chosen, adds = !NSEvent.modifierFlags.isDisjoint(with: [.shift, .command])
        leaves = adds && had.contains(item.id)
        if adds { if !leaves { easel.select(had.union(unit)) } } else if !had.contains(item.id) { easel.select(unit) }
        let along = easel.reach(easel.chosen)
        let moving = easel.file.items.filter { along.contains($0.id) && $0.kind != .link }
        start = Dictionary(moving.map { ($0.id, $0.frame) }) { a, _ in a }
        startBox = moving.reduce(.null) { $0.union($1.box) }
    }
    private func openInside() {
        if item.kind == .file { if !easel.openFile(item) { browser.showToast(String(localized: "The file itself is on the Mac it was added from")) } }
        else if let board = item.board {
            if easel.isOwn(item.id) || Easel.list().contains(where: { $0.id == board }) { browser.openEasel(board) }
            else { browser.showToast(String(localized: "That easel isn’t shared with you")) }
        }
    }
    private func end() { if let before, before != easel.file { easel.registerUndo(before) }; before = nil }

    /// One gesture for all of it: separate ones for a click, a double-click and a drag wait for each other, and now
    /// and then none of them wins.
    private var clickOrMove: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if before == nil {
                    begin()
                    if editing != item.id { editing = nil }
                }
                guard isMoving || hypot(v.translation.width, v.translation.height) > 3 else { return }
                if !isMoving { isMoving = true; easel.isDragging = true }
                var d = CGSize(width: v.translation.width / easel.scale, height: v.translation.height / easel.scale)
                // ⇧ keeps it on one line, as other apps do.
                if NSEvent.modifierFlags.contains(.shift) { if abs(d.width) > abs(d.height) { d.height = 0 } else { d.width = 0 } }
                // Over a column it's the column that puts it in its place.
                if easel.target != nil { easel.show([]) } else {
                    let more = easel.snap(startBox.offsetBy(dx: d.width, dy: d.height), moving: Set(start.keys))
                    d.width += more.width; d.height += more.height
                }
                var f = easel.file
                for i in f.items.indices {
                    guard let from = start[f.items[i].id] else { continue }
                    f.items[i].x = from.minX + d.width
                    f.items[i].y = from.minY + d.height
                }
                easel.file = f
                if item.kind.isStacked, let now = f.items.first(where: { $0.id == item.id })?.frame {
                    let over = easel.column(at: CGPoint(x: now.midX, y: min(now.midY, now.minY + 60)))
                    if over != easel.target { withAnimation(Motion.snappy) { easel.target = over } }
                }
            }
            .onEnded { _ in
                easel.show([]); easel.isDragging = false
                if isMoving {
                    withAnimation(Motion.snappy) {
                        var f = easel.file
                        // One that's in a column that moves along stays in it.
                        for i in f.items.indices where easel.chosen.contains(f.items[i].id) && f.items[i].kind.isStacked {
                            if let c = f.items[i].column, easel.chosen.contains(c) { continue }
                            f.items[i].column = easel.target
                        }
                        Easel.arrange(&f)
                        easel.file = f
                        easel.target = nil
                    }
                }
                end()
                if isMoving { isMoving = false; return }
                guard NSApp.currentEvent?.clickCount == 2 else {
                    if leaves { easel.select(easel.chosen.subtracting(easel.unit(item.id))) }
                    else if NSEvent.modifierFlags.isDisjoint(with: [.shift, .command]) {
                        easel.select(easel.unit(item.id))
                        if item.kind == .comment { editing = item.id }
                    }
                    return
                }
                // Into the group: from here it's about this one.
                easel.selection = item.id
                switch item.kind {
                case .page: open()
                case .note, .text, .todo, .column, .shape, .section, .table, .comment: editing = item.id
                case .file, .board: openInside()
                case .drawing, .picture, .link, .stamp: break
                }
            }
    }
}

/// The frame around what's selected: a line that fits it exactly, a handle on each corner and sides you can pull.
/// Drawn over the canvas rather than on it, so it's as crisp and as easy to grab at any zoom.
private struct EaselSelection: View {
    let item: EaselItem
    let easel: Easel
    @State private var before: EaselFile?
    @State private var start: EaselItem?
    /// The end of a line being pulled out of it, from its middle, in the view.
    @State private var pulling: CGSize?
    /// How it was turned when it began to be turned further.
    @State private var turning: Double?

    private static let corners: [(x: CGFloat, y: CGFloat, at: FrameResizePosition)] = [(-1, -1, .topLeading), (1, -1, .topTrailing), (-1, 1, .bottomLeading), (1, 1, .bottomTrailing)]
    /// A page and a drawing keep their shape, so only their corners pull. A text is as tall as its words.
    private var sides: [(x: CGFloat, y: CGFloat, at: FrameResizePosition)] {
        switch item.kind {
        case .page, .drawing, .picture, .file, .link, .stamp, .comment: []
        case .text, .todo, .column, .table: [(-1, 0, .leading), (1, 0, .trailing)]
        case .note, .board, .shape, .section: [(-1, 0, .leading), (1, 0, .trailing), (0, -1, .top), (0, 1, .bottom)]
        }
    }

    var body: some View {
        let w = item.w * easel.scale, h = item.h * easel.scale
        ZStack {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5).padding(-1.5).allowsHitTesting(false)
            ForEach(sides, id: \.at) { s in
                Color.clear.contentShape(.rect)
                    .frame(width: s.x == 0 ? max(0, w - 12) : 10, height: s.y == 0 ? max(0, h - 12) : 10)
                    .pointerStyle(.frameResize(position: s.at))
                    .gesture(pull(s.x, s.y))
                    .offset(x: s.x * w / 2, y: s.y * h / 2)
            }
            ForEach([.todo, .column, .table].contains(item.kind) || item.isPointer == true ? [] : Self.corners, id: \.at) { c in
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: 9, height: 9)
                    .frame(width: 20, height: 20).contentShape(.rect)
                    .pointerStyle(.frameResize(position: c.at))
                    .gesture(pull(c.x, c.y))
                    .offset(x: c.x * (w / 2 + 0.75), y: c.y * (h / 2 + 0.75))
            }
        }
        .overlay { connector(w, h) }
        .overlay { if ![.column, .section].contains(item.kind), item.column == nil { turner(h) } }
        .frame(width: w, height: h)
        .rotationEffect(.degrees(item.turned))
        .position(x: item.x * easel.scale + easel.offset.width + w / 2, y: item.y * easel.scale + easel.offset.height + h / 2)
        .accessibilityHidden(true)
    }

    /// Pull a line out of it to another card.
    private func connector(_ w: CGFloat, _ h: CGFloat) -> some View {
        let at = CGSize(width: w / 2 + 22, height: 0)
        return ZStack {
            if let p = pulling {
                Path { l in
                    l.move(to: CGPoint(x: w, y: h / 2))
                    l.addLine(to: CGPoint(x: w / 2 + p.width, y: h / 2 + p.height))
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 5])).allowsHitTesting(false)
            }
            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(Color.accentColor, in: .circle).frame(width: 26, height: 26).contentShape(.circle)
                .offset(pulling ?? at)
                .help("Drag to another card to connect them")
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { v in
                        let d = turn(v.translation, by: -item.turned)
                        pulling = CGSize(width: at.width + d.width, height: at.height + d.height)
                    }
                    .onEnded { _ in
                        if let p = pulling.map({ turn($0, by: item.turned) }) {
                            let c = CGPoint(x: item.frame.midX + p.width / easel.scale, y: item.frame.midY + p.height / easel.scale)
                            if let other = easel.card(at: c, except: item.id) { withAnimation(Motion.snappy) { easel.connect(item.id, to: other.id) } }
                        }
                        pulling = nil
                    })
        }
    }

    /// Under it: drag round to turn it. It catches at every quarter; ⇧ goes in steps of 15°, a double-click sets it straight.
    private func turner(_ h: CGFloat) -> some View {
        Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(Color.accentColor, in: .circle).frame(width: 26, height: 26).contentShape(.circle)
            .overlay {
                if turning != nil {
                    Text(verbatim: "\(Int(item.turned.rounded()))°").font(.system(size: 11, weight: .semibold)).monospacedDigit().fixedSize()
                        .padding(.horizontal, 8).frame(height: 22).background(.regularMaterial, in: .capsule)
                        .rotationEffect(.degrees(-item.turned)).offset(y: 30)
                }
            }
            .pointerStyle(turning == nil ? .grabIdle : .grabActive)
            .help("Drag to rotate")
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { v in
                    if turning == nil { turning = item.turned }
                    guard let from = turning, hypot(v.translation.width, v.translation.height) > 1 else { return }
                    let was = turn(CGSize(width: 0, height: h / 2 + 22), by: from)
                    let now = atan2(was.height + v.translation.height, was.width + v.translation.width) - atan2(was.height, was.width)
                    var a = from + now * 180 / .pi
                    if NSEvent.modifierFlags.contains(.shift) { a = (a / 15).rounded() * 15 }
                    else if abs(a - (a / 90).rounded() * 90) < 3 { a = (a / 90).rounded() * 90 }
                    a = a.truncatingRemainder(dividingBy: 360)
                    if a > 180 { a -= 360 } else if a <= -180 { a += 360 }
                    easel.change(item.id, isDone: false) { $0.angle = a == 0 ? nil : a }
                }
                .onEnded { _ in
                    turning = nil
                    let straight = NSApp.currentEvent?.clickCount == 2
                    withAnimation(Motion.snappy) { easel.change(item.id, isDone: true) { if straight { $0.angle = nil } } }
                })
            .offset(y: h / 2 + 22)
    }

    private func turn(_ d: CGSize, by degrees: Double) -> CGSize {
        let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
        return CGSize(width: d.width * c - d.height * s, height: d.width * s + d.height * c)
    }

    /// The opposite corner or side stays where it is.
    private func pull(_ sx: CGFloat, _ sy: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if before == nil { before = easel.file; start = item; easel.isDragging = true }
                guard let from = start else { return }
                let pulled = turn(v.translation, by: -from.turned)
                let least: CGFloat = [.page, .column, .section].contains(item.kind) ? 160 : item.kind == .todo || item.kind == .board ? 120 : 30
                var w = max(least, from.w + sx * pulled.width / easel.scale)
                var h = max(24, from.h + sy * pulled.height / easel.scale)
                var size: Double?
                switch item.kind {
                case .page, .drawing, .picture, .file, .stamp:
                    let f = max(w / from.w, h / from.h, least / from.w)
                    w = from.w * f; h = from.h * f
                case .text where sy != 0:
                    // A corner makes the words larger with the box.
                    let old = (from.style ?? .init(for: .text)).size, f = max(w / from.w, 8 / old)
                    size = (old * f).rounded()
                    w = from.w * f; h = from.h * f
                case .text, .todo, .column, .table, .comment: h = item.h
                case .shape where sx != 0 && sy != 0 && NSEvent.modifierFlags.contains(.shift):
                    // As other apps do: a circle stays a circle.
                    let f = max(w / from.w, h / from.h, 30 / from.w, 24 / from.h)
                    w = from.w * f; h = from.h * f
                case .note, .board, .link, .shape, .section: break
                }
                var others: [CGRect] = []
                if from.turned == 0, item.column == nil, item.kind != .text || sy == 0 {
                    let keeps = [.page, .drawing, .picture, .file, .stamp].contains(item.kind) || item.kind == .shape && sx != 0 && sy != 0 && NSEvent.modifierFlags.contains(.shift)
                    let fits = [.text, .todo, .column, .table, .comment].contains(item.kind)
                    others = easel.snapSize(item.id, from: from.frame, w: &w, h: &h, sx: sx, sy: fits ? 0 : sy, keepsShape: keeps)
                    w = max(least, w); h = max(24, h)
                }
                // Its middle moves half as far as the side that's pulled, along the way it's turned. A page's and a
                // drawing's height follow their width, so a side without a pull in that direction grows downwards.
                let moved = turn(CGSize(width: (sx < 0 ? -1 : 1) * (w - from.w) / 2, height: (sy < 0 ? -1 : 1) * (h - from.h) / 2), by: from.turned)
                easel.update(item.id) {
                    $0.frame = CGRect(x: from.x + from.w / 2 + moved.width - w / 2, y: from.y + from.h / 2 + moved.height - h / 2, width: w, height: h)
                    if let size { var st = $0.style ?? .init(for: .text); st.size = size; $0.style = st }
                }
                if let now = easel.file.items.first(where: { $0.id == item.id })?.frame {
                    easel.show(SmartGuides.lines(now, xs: sx == 0 ? [] : [sx > 0 ? now.maxX : now.minX], ys: sy == 0 ? [] : [sy > 0 ? now.maxY : now.minY], among: others))
                }
            }
            .onEnded { _ in
                easel.show([]); easel.isDragging = false
                withAnimation(Motion.snappy) { var f = easel.file; Easel.arrange(&f); easel.file = f }
                if let before, before != easel.file { easel.registerUndo(before) }
                before = nil; start = nil
            }
    }
}

/// What it looks like, on the canvas and in the shared picture.
struct EaselItemContent: View {
    let item: EaselItem
    let easel: Easel
    @Binding var isEditing: Bool

    var body: some View {
        switch item.kind {
        case .page: page
        case .note:
            words(prompt: "Note").padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .foregroundStyle(style.color.map { AnyShapeStyle(EaselColor.of($0)) } ?? AnyShapeStyle(EaselColor.ink(on: item.color)))
                .background(EaselColor.paper(item.color, softer: 0.55), in: .rect(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        case .text:
            words(prompt: "Text")
                .foregroundStyle(style.color.map { AnyShapeStyle(EaselColor.of($0)) } ?? AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
                // As tall as its words.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    easel.fit(item.id, height: h)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .shape: shape
        case .todo: EaselTodo(item: item, easel: easel, isEditing: $isEditing)
        case .column: column
        case .section: EaselSectionLook(item: item, easel: easel, isEditing: $isEditing)
        case .board: board
        case .file: if item.isPointer == true { pointer } else { page }
        case .table: EaselTable(item: item, easel: easel, isEditing: $isEditing)
        case .comment: EaselComment(item: item, easel: easel, isEditing: $isEditing)
        case .stamp: EaselStamp(name: item.text)
        case .link: EmptyView()
        case .picture:
            Group { if let picture = easel.picture(item.id) { Image(nsImage: picture).resizable() } else { Color.primary.opacity(0.08) } }
                .clipShape(.rect(cornerRadius: 8, style: .continuous)).shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        case .drawing:
            GeometryReader { g in
                Path { p in p.addLines(item.points.filter { $0.count == 2 }.map { CGPoint(x: $0[0] * g.size.width, y: $0[1] * g.size.height) }) }
                    .stroke(EaselColor.of(item.color), style: EaselPen.style(item.lineWidth, marker: item.isMarker))
                    .opacity(item.isMarker ? EaselPen.markerOpacity : 1)
            }
        }
    }

    private var shape: some View {
        let s = item.shape ?? .square, room = s.room, isOutline = item.isOutline ?? false
        return Group {
            // Nothing is asked for: an empty shape is fine as it is.
            if isEditing || !item.text.isEmpty { words(prompt: "").fixedSize(horizontal: false, vertical: true) } else { Color.clear }
        }
        .padding(10)
        .padding(EdgeInsets(top: room.1 * item.h, leading: room.0 * item.w, bottom: room.3 * item.h, trailing: room.2 * item.w))
        .frame(width: item.w, height: item.h, alignment: style.height == .top ? .top : style.height == .bottom ? .bottom : .center)
        .foregroundStyle(style.color.map { AnyShapeStyle(EaselColor.of($0)) } ?? (isOutline ? AnyShapeStyle(.primary) : AnyShapeStyle(EaselColor.ink(on: item.color))))
        .background { EaselShapeLook(shape: s, color: item.color, isOutline: isOutline) }
    }

    private var column: some View {
        let count = easel.file.items.count { $0.column == item.id }, isTarget = easel.target == item.id
        return HStack(spacing: 8) {
            Circle().fill(EaselColor.of(item.color)).frame(width: 9, height: 9)
            Group {
                if isEditing { EaselWords(item: item, easel: easel) { isEditing = false } }
                else if item.text.isEmpty { Text("Column").opacity(0.4) }
                else { Text(verbatim: item.text).lineLimit(1) }
            }
            .font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 6)
            if count > 0 { Text(count, format: .number).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 14).frame(height: 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(EaselColor.of(item.color).opacity(isTarget ? 0.22 : 0.07), in: .rect(cornerRadius: 14, style: .continuous))
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.7), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isTarget ? AnyShapeStyle(EaselColor.of(item.color)) : AnyShapeStyle(.primary.opacity(0.1)), lineWidth: isTarget ? 2 : 0.5))
    }

    /// Another easel: its name now, and how much is on it.
    private var board: some View {
        let inner = item.board.flatMap { id in easel.isOwn(item.id) ? Easel.with(id) : nil }
        let name = inner?.file.title ?? item.text
        return VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "scribble.variable").font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
            Spacer(minLength: 0)
            Text(verbatim: name.isEmpty ? String(localized: "Untitled Easel") : name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let n = inner?.cards.count { Text("\(n) cards").font(.system(size: 11)).opacity(0.75) }
        }
        .foregroundStyle(.white).padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(EaselColor.of(item.color).mix(with: .black, by: EaselColor.all.indices.contains(item.color) || EaselColor.isDark(item.color) ? 0.3 : 0.55).gradient, in: .rect(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }

    private var fileSymbol: String {
        let ending = ((item.file ?? "") as NSString).pathExtension.lowercased()
        if ending == "pdf" { return "doc.richtext" }
        return UTType(filenameExtension: ending)?.conforms(to: .movie) == true ? "play.rectangle" : "doc"
    }

    /// Only its icon and name.
    private var pointer: some View {
        HStack(spacing: 9) {
            Group {
                if let p = item.original { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable() } else { Image(systemName: "doc").resizable().scaledToFit().padding(4).foregroundStyle(.secondary) }
            }
            .frame(width: 28, height: 28)
            Text(verbatim: item.text).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }

    private var page: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.white
                if let picture = easel.picture(item.id) { Image(nsImage: picture).resizable().scaledToFill().frame(width: item.w, height: max(0, item.h - 30), alignment: .top) }
                if easel.refreshing.contains(item.id) { ProgressView().controlSize(.small).padding(10).background(.regularMaterial, in: .circle) }
            }
            .frame(width: item.w, height: max(0, item.h - 30)).clipped()
            HStack(spacing: 7) {
                if let url = item.url { FaviconView(url: url, size: 13, letter: item.text) }
                else { Image(systemName: fileSymbol).font(.system(size: 12)).foregroundStyle(.secondary) }
                Text(verbatim: item.text).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer(minLength: 6)
                if let taken = item.taken { Text(taken, format: .dateTime.hour().minute()).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit() }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private var style: EaselTextStyle { item.style ?? .init(for: item.kind) }

    private func words(prompt: LocalizedStringKey) -> some View {
        Group {
            if isEditing { EaselWords(item: item, easel: easel) { isEditing = false } }
            else if item.text.isEmpty { Text(prompt).opacity(0.35) }
            else { Text(verbatim: item.text) }
        }
        .modifier(EaselTextLook(style: style))
    }
}

/// The font, the lines and the effect.
private struct EaselTextLook: ViewModifier {
    let style: EaselTextStyle
    func body(content: Content) -> some View {
        let look = content.font(style.font).italic(style.italic).underline(style.underline).strikethrough(style.strike)
            .multilineTextAlignment(style.side == .leading ? .leading : style.side == .center ? .center : .trailing)
        Group {
            switch style.effect {
            case .none: look
            case .shadow: look.shadow(color: .black.opacity(0.45), radius: style.size / 12, x: 0, y: style.size / 12)
            case .outline:
                let c = Color(nsColor: .textBackgroundColor), d = max(1, style.size / 24)
                look.shadow(color: c, radius: 0, x: d, y: d).shadow(color: c, radius: 0, x: -d, y: -d)
                    .shadow(color: c, radius: 0, x: d, y: -d).shadow(color: c, radius: 0, x: -d, y: d)
            case .glow:
                let c = style.color.map(EaselColor.of) ?? .accentColor
                look.shadow(color: c.opacity(0.8), radius: style.size / 5).shadow(color: c.opacity(0.5), radius: style.size / 2.5)
            case .highlight:
                look.padding(.horizontal, style.size / 5).background(Color.yellow.opacity(0.4), in: .rect(cornerRadius: style.size / 6, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: style.side == .leading ? .leading : style.side == .center ? .center : .trailing)
    }
}

/// Above selected words: how they look.
private struct EaselTextBar: View {
    /// To place it. It's as wide as its buttons, so its ends are as far from them as its top.
    static func width(_ kind: EaselItem.Kind) -> CGFloat { kind == .text ? 362 : 392 }
    let item: EaselItem
    let easel: Easel
    @State private var picksShape = false
    @State private var picksPaper = false
    @State private var picksInk = false
    private var style: EaselTextStyle { item.style ?? .init(for: item.kind) }

    private func change(_ edit: (inout EaselItem) -> Void) {
        easel.change { f in if let i = f.items.firstIndex(where: { $0.id == item.id }) { edit(&f.items[i]) } }
    }
    private func set(_ edit: (inout EaselTextStyle) -> Void) {
        var new = style
        edit(&new)
        easel.change { f in if let i = f.items.firstIndex(where: { $0.id == item.id }) { f.items[i].style = new } }
    }
    private func bind<V>(_ path: WritableKeyPath<EaselTextStyle, V>) -> Binding<V> { Binding { style[keyPath: path] } set: { v in set { $0[keyPath: path] = v } } }

    var body: some View {
        HStack(spacing: 2) {
            if item.kind == .note {
                colour("Note Colour", $picksPaper) { StickyNote(size: 15, paper: EaselColor.of(item.color)) } row: {
                    EaselColorRow(shown: item.color) { i, done in easel.change(item.id, isDone: done) { $0.color = i } }
                }
            }
            if item.kind == .shape {
                Button { picksShape.toggle() } label: {
                    EaselShapeLook(shape: item.shape ?? .square, color: item.color, isOutline: item.isOutline ?? false, line: 1.5)
                        .frame(width: 15, height: 15).frame(width: 28, height: 28).modifier(BarHover(isOn: picksShape))
                }
                .buttonStyle(.plain).help("Shape").accessibilityLabel(Text("Shape"))
                .popover(isPresented: $picksShape, arrowEdge: .top) {
                    EaselShapePicker(current: item.shape ?? .square, color: item.color, isOutline: item.isOutline ?? false) { v in change { $0.shape = v } }
                        recolor: { v, done in easel.change(item.id, isDone: done) { $0.color = v } } setOutline: { v in change { $0.isOutline = v ? true : nil } }
                }
            }
            menu("Font", width: 84) {
                Picker("Font", selection: bind(\.face)) {
                    ForEach(EaselTextStyle.Face.allCases, id: \.self) { Text(Self.name($0)).tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            } label: { Text(Self.name(style.face)).font(.system(size: 12, weight: .medium)).lineLimit(1) }
            menu("Size", width: 38) {
                Picker("Size", selection: bind(\.size)) {
                    ForEach(EaselTextStyle.sizes, id: \.self) { Text(Int($0), format: .number).tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            } label: { Text(Int(style.size), format: .number).font(.system(size: 12, weight: .medium)).monospacedDigit() }
            line
            toggle("bold", "Bold", \.bold)
            toggle("italic", "Italic", \.italic)
            toggle("underline", "Underline", \.underline)
            toggle("strikethrough", "Strikethrough", \.strike)
            line
            menu("Alignment", width: 28) {
                Picker("Alignment", selection: bind(\.side)) {
                    Label("Left", systemImage: "text.alignleft").tag(EaselTextStyle.Side.leading)
                    Label("Centre", systemImage: "text.aligncenter").tag(EaselTextStyle.Side.center)
                    Label("Right", systemImage: "text.alignright").tag(EaselTextStyle.Side.trailing)
                }.pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
                if item.kind == .shape {
                    Picker("Height", selection: Binding { style.height ?? .middle } set: { v in set { $0.height = v } }) {
                        Label("Top", systemImage: "align.vertical.top").tag(EaselTextStyle.Height.top)
                        Label("Middle", systemImage: "align.vertical.center").tag(EaselTextStyle.Height.middle)
                        Label("Bottom", systemImage: "align.vertical.bottom").tag(EaselTextStyle.Height.bottom)
                    }.pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
                }
            } label: { Image(systemName: style.side == .leading ? "text.alignleft" : style.side == .center ? "text.aligncenter" : "text.alignright").font(.system(size: 12)) }
            colour("Text Colour", $picksInk) {
                // An A over its colour, so it isn't taken for the note's.
                VStack(spacing: 1) {
                    Text(verbatim: "A").font(.system(size: 12, weight: .semibold))
                    Capsule().fill(style.color.map { AnyShapeStyle(EaselColor.of($0)) } ?? AnyShapeStyle(.primary)).frame(width: 13, height: 3)
                }
            } row: {
                EaselColorRow(shown: style.color) { i, done in easel.change(item.id, isDone: done) { var st = $0.style ?? .init(for: $0.kind); st.color = i; $0.style = st } }
                Divider().frame(height: 16).padding(.horizontal, 4)
                Button { set { $0.color = nil } } label: {
                    Text("Automatic").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 28).modifier(BarHover(isOn: style.color == nil))
                }.buttonStyle(.plain)
            }
            menu("Effect", width: 28) {
                Picker("Effect", selection: bind(\.effect)) {
                    Text("None").tag(EaselTextStyle.Effect.none)
                    Text("Shadow").tag(EaselTextStyle.Effect.shadow)
                    Text("Outline").tag(EaselTextStyle.Effect.outline)
                    Text("Glow").tag(EaselTextStyle.Effect.glow)
                    Text("Highlight").tag(EaselTextStyle.Effect.highlight)
                }.pickerStyle(.inline).labelsHidden()
            } label: { Image(systemName: "sparkles").font(.system(size: 12)).foregroundStyle(style.effect == .none ? .primary : Color.accentColor) }
        }
        // The buttons are 28 high in a bar of 38: 5 all around.
        .padding(5).fixedSize().glassEffect(.regular, in: .capsule)
    }

    private var line: some View { Divider().frame(height: 16).padding(.horizontal, 3) }

    private static func name(_ f: EaselTextStyle.Face) -> LocalizedStringKey {
        switch f { case .standard: "Standard"; case .rounded: "Rounded"; case .serif: "Serif"; case .mono: "Mono"; case .hand: "Handwritten" }
    }

    private func colour(_ help: LocalizedStringKey, _ isOpen: Binding<Bool>, @ViewBuilder label: () -> some View, @ViewBuilder row: @escaping () -> some View) -> some View {
        Button { isOpen.wrappedValue.toggle() } label: { label().frame(width: 28, height: 28).modifier(BarHover(isOn: isOpen.wrappedValue)) }
            .buttonStyle(.plain).help(Text(help)).accessibilityLabel(Text(help))
            .popover(isPresented: isOpen, arrowEdge: .top) { HStack(spacing: 0, content: row).padding(.horizontal, 10).padding(.vertical, 6) }
    }

    private func toggle(_ symbol: String, _ help: LocalizedStringKey, _ path: WritableKeyPath<EaselTextStyle, Bool>) -> some View {
        let on = style[keyPath: path]
        return Button { set { $0[keyPath: path].toggle() } } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 28, height: 28).modifier(BarHover(isOn: on))
        }
        .buttonStyle(.plain).help(Text(help)).accessibilityLabel(Text(help)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func menu(_ help: LocalizedStringKey, width: CGFloat, @ViewBuilder content: () -> some View, @ViewBuilder label: () -> some View) -> some View {
        Menu(content: content) { label().frame(width: width, height: 28).modifier(BarHover()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(Text(help)).accessibilityLabel(Text(help))
    }
}

struct EaselWords: View {
    let item: EaselItem
    let easel: Easel
    let done: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, axis: .vertical).textFieldStyle(.plain)
            .focused($focused)
            .onAppear { text = item.text; focused = true }
            .onChange(of: focused) { if !focused { finish() } }
            .onExitCommand(perform: finish)
            .onDisappear(perform: keep)
    }
    private func keep() { if text != item.text { easel.change { f in if let i = f.items.firstIndex(where: { $0.id == item.id }) { f.items[i].text = text } } } }
    private func finish() { keep(); done() }
}

/// Apple's sheet for making a picture into another with words. What comes back takes its place.
private struct Restyle: ViewModifier {
    @Binding var isOn: Bool
    let easel: Easel
    func body(content: Content) -> some View {
        let item = easel.chosenPicture
        content.imagePlaygroundSheet(isPresented: $isOn, concept: "", sourceImage: item.flatMap { easel.picture($0.id) }.map { Image(nsImage: $0) }) { url in
            if let item, let image = NSImage(contentsOf: url) { withAnimation(Motion.snappy) { easel.replace(item, with: image) } }
        }
    }
}
