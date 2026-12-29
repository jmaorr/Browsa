import AppKit
import BrowserCore
import BrowserEngine
import Suggest
import PDFKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// A canvas in a tab: captures of pages that can be brought up to date, notes, text and drawings. browsa://easel/<its id>.
/// Kept on this Mac, as a file and a folder of pictures. Shared as a picture or a PDF, or live with others nearby
/// (`EaselLive`): nothing is uploaded.
enum EaselPage {
    static func isEasel(_ url: URL?) -> Bool { url?.scheme == "browsa" && url?.host() == "easel" }
    static func id(_ url: URL?) -> UUID? { isEasel(url) ? url.flatMap { UUID(uuidString: $0.lastPathComponent) } : nil }
    static func url(_ id: UUID) -> URL { URL(string: "browsa://easel/\(id.uuidString)")! }
}

struct EaselItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case page, note, text, drawing
        /// A to-do list, a picture, a PDF or a video, a column that stacks what's in it, another easel, a line from one thing to another.
        case todo, picture, file, column, board, link
        /// A circle, a star and so on, with words inside.
        case shape
        /// A named area that takes what lies on it along.
        case section
        /// Rows and columns of words, a pin with what people said, and a reaction (its name is the text).
        case table, comment, stamp
        /// What can be stacked in a column.
        var isStacked: Bool { ![.column, .section, .link, .comment, .stamp].contains(self) }
        var hasPicture: Bool { self == .page || self == .picture || self == .file }
        /// Both sides of it are the user's; the others keep their shape.
        var isLoose: Bool { [.note, .todo, .column, .shape, .section, .table].contains(self) }
    }
    var id = UUID()
    var kind: Kind
    var x: Double, y: Double, w: Double, h: Double
    var text = ""
    /// A note's or a drawing's colour (`EaselColor`).
    var color = 0
    /// Of a page.
    var url: URL?
    var taken: Date?
    /// Of a note's words or a text. Nil until something is changed.
    var style: EaselTextStyle?
    /// Of a drawing: points as parts of its width and height, so it scales with them.
    var points: [[Double]] = []
    // Optional, all of these: easels from before they existed have none.
    /// Of a to-do list: which lines of its text are done.
    var done: [Int]?
    /// Turned round its middle, in degrees, clockwise. Its frame is as if it weren't.
    var angle: Double?
    /// Of a drawing: how thick it is (nil is 3), and whether it's a marker's.
    var line: Double?
    var marker: Bool?
    /// Of a shape: which, and whether it's only its outline.
    var shape: EaselShape?
    var isOutline: Bool?
    /// Of a table, row by row.
    var cells: [[String]]?
    /// Of a comment. None yet while the first is being written.
    var remarks: [EaselRemark]?
    /// Of a line: its colour, whether it's dashed, how many arrowheads (nil is one), and where its ends are when they're on nothing.
    var ink: Int?, isDashed: Bool?, heads: Int?, ends: [Double]?
    /// Of a line in a diagram: whether it goes sideways or down, wherever the two are.
    var isAcross: Bool?
    /// Of a line: the side of a card it was put on. Nil picks the best one.
    var fromSide: ElbowRoute.Side?, toSide: ElbowRoute.Side?
    /// Of a line: what it goes from and to.
    var from: UUID?, to: UUID?
    /// Of a file: the name of the copy kept with the easel. Only on the Mac it was dropped on.
    var file: String?
    /// Of a file that wasn't copied but is only pointed to, and where it is on this Mac. That never goes to anyone else.
    var isPointer: Bool?, original: String?
    /// The page of a PDF that's shown; nil is the first.
    var page: Int?
    /// Of another easel.
    var board: UUID?
    /// The column it's in.
    var column: UUID?
    /// The ones with the same are chosen and moved together.
    var group: UUID?
    /// Which Mac added a page: only that one visits it, with its own sign-ins.
    var by: UUID?

    var frame: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set { x = newValue.minX; y = newValue.minY; w = newValue.width; h = newValue.height }
    }

    var turned: Double { angle ?? 0 }
    /// Where it is on the canvas once turned.
    var box: CGRect {
        guard turned != 0 else { return frame }
        let c = abs(cos(turned * .pi / 180)), s = abs(sin(turned * .pi / 180)), bw = w * c + h * s, bh = w * s + h * c
        return CGRect(x: x + (w - bw) / 2, y: y + (h - bh) / 2, width: bw, height: bh)
    }
}

/// How the words of a note or a text look. One style for the whole of it.
struct EaselTextStyle: Codable, Equatable {
    enum Face: String, Codable, CaseIterable { case standard, rounded, serif, mono, hand }
    enum Effect: String, Codable, CaseIterable { case none, shadow, outline, glow, highlight }
    enum Side: String, Codable, CaseIterable { case leading, center, trailing }
    var face = Face.standard
    var size: Double
    var bold: Bool
    var italic = false, underline = false, strike = false
    var side = Side.leading
    /// Nil follows the light or dark canvas.
    var color: Int?
    var effect = Effect.none
    enum Height: String, Codable, CaseIterable { case top, middle, bottom }
    /// Of a shape's words; nil is the middle.
    var height: Height?

    init(for kind: EaselItem.Kind) {
        size = kind == .text ? 22 : kind == .shape ? 16 : 14; bold = kind == .text
        if kind == .shape { side = .center }
    }

    static let sizes: [Double] = [12, 14, 18, 22, 28, 36, 48, 64, 96]

    var font: Font {
        let weight: Font.Weight = bold ? .semibold : .regular
        return switch face {
        case .standard: .system(size: size, weight: weight)
        case .rounded: .system(size: size, weight: weight, design: .rounded)
        case .serif: .system(size: size, weight: weight, design: .serif)
        case .mono: .system(size: size, weight: weight, design: .monospaced)
        case .hand: .custom(bold ? "Noteworthy-Bold" : "Noteworthy-Light", size: size)
        }
    }
}

struct EaselFile: Codable, Equatable {
    var title = ""
    var items: [EaselItem] = []
}

@MainActor @Observable
final class Easel {
    let id: UUID
    var file = EaselFile() { didSet { if file != oldValue { scheduleSave(); if !isReceiving { live?.changed() } } } }
    /// While others are at it too.
    private(set) var live: EaselLive?
    @ObservationIgnored private var isReceiving = false
    /// The one that's selected. Several are in `picked`, and then this is nil.
    var selection: UUID? { didSet { if selection != nil, !picked.isEmpty { picked = [] }; if selection != oldValue { live?.select(selection) } } }
    var picked: Set<UUID> = []
    /// The column something is being dragged over.
    var target: UUID?
    var isSorting = false
    /// While something is moved or resized. The bar over it steps aside, so you see what you line it up with.
    var isDragging = false
    /// What it lines up with then.
    var guides: [SmartGuides.Guide] = []
    /// Files waiting for an answer: the document itself, or only a link to it.
    var asked: (urls: [URL], at: CGPoint?)?
    /// Says something in the window it's in.
    @ObservationIgnored var say: ((String) -> Void)?
    private(set) var refreshing: Set<UUID> = []
    /// Goes up when a picture changes, so views read it again.
    private(set) var pictureVersion = 0
    @ObservationIgnored private var pictures: [UUID: NSImage] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Every change is a step of its own. Left to itself, it puts what happens close together in one.
    @ObservationIgnored let undo: UndoManager = { let u = UndoManager(); u.groupsByEvent = false; return u }()
    @ObservationIgnored private var changing: EaselFile?

    /// Where you're looking: a point on the canvas is drawn at itself × scale + offset. There are no edges.
    var scale: CGFloat = 1
    var offset = CGSize.zero
    /// The size of the view it's in, once there is one.
    @ObservationIgnored var viewSize = CGSize.zero
    /// Until you move or zoom, it keeps fitting when its place changes size.
    @ObservationIgnored var isFitted = true
    static let scales: ClosedRange<CGFloat> = 0.1...4

    /// The canvas point at a point of the view.
    func canvas(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.width) / scale, y: (p.y - offset.height) / scale) }

    /// Zooms with the point under the pointer staying where it is.
    func zoom(to new: CGFloat, at p: CGPoint? = nil) {
        let p = p ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), c = canvas(p)
        scale = min(max(new, Self.scales.lowerBound), Self.scales.upperBound)
        offset = CGSize(width: p.x - c.x * scale, height: p.y - c.y * scale)
    }

    /// Around everything on it.
    var bounds: CGRect? {
        let cards = file.items.filter { $0.kind != .link }
        let all = cards.map(\.box) + looseEnds.map { CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2) }
        return all.first.map { all.dropFirst().reduce($0) { $0.union($1) } }
    }

    /// Everything in view, clear of the title and the tools, and no larger than life.
    func zoomToFit() {
        guard let b = bounds else { scale = 1; offset = .zero; return }
        show(b)
    }

    func show(_ b: CGRect, upTo most: CGFloat = 1) {
        guard viewSize.width > 0 else { return }
        let room = CGRect(x: 40, y: 64, width: max(100, viewSize.width - 80), height: max(100, viewSize.height - 144))
        scale = min(max(min(room.width / b.width, room.height / b.height), Self.scales.lowerBound), most)
        offset = CGSize(width: room.midX - b.midX * scale, height: room.midY - b.midY * scale)
    }

    /// On this Mac. A folder of your choice is kept the same as this one: `EaselCloud`.
    nonisolated static var home: URL { AppFolders.support.appending(path: "Easels", directoryHint: .isDirectory) }
    private var path: URL { Self.home.appending(path: id.uuidString + ".json") }
    var livePath: URL { Self.home.appending(path: id.uuidString + ".live") }
    private func filePath(_ name: String) -> URL { Self.home.appending(path: id.uuidString, directoryHint: .isDirectory).appending(path: name) }
    private func picturePath(_ item: UUID) -> URL { Self.home.appending(path: id.uuidString, directoryHint: .isDirectory).appending(path: item.uuidString + ".png") }

    private static var open: [UUID: Easel] = [:]
    /// In the Trash since Browsa was opened. A tab that's still closing, or a copy that was just coming in, doesn't bring one back.
    private(set) static var gone: Set<UUID> = []
    static func forget(_ id: UUID) { gone.insert(id); if let e = open.removeValue(forKey: id) { e.leave(); e.saving?.cancel(); e.isGone = true } }
    static func remember(_ id: UUID) { gone.remove(id); open[id] = nil }
    @ObservationIgnored private var isGone = false
    /// As it is on disk.
    @ObservationIgnored private var saved: EaselFile?
    static func opened(_ id: UUID) -> Easel? { open[id] }
    static func with(_ id: UUID) -> Easel {
        EaselCloud.shared.soon()
        if let e = open[id] { return e }
        let e = Easel(id: id)
        open[id] = e
        return e
    }

    private init(id: UUID) {
        self.id = id
        if let data = try? Data(contentsOf: path) {
            if let read = try? JSONDecoder().decode(EaselFile.self, from: data) { file = read; saved = read }
            // Never write over a file that can't be read.
            else { try? FileManager.default.moveItem(at: path, to: path.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))")) }
        }
    }

    /// Every easel on this Mac, the last changed first.
    static func list() -> [(id: UUID, title: String)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { f -> (UUID, String, Date)? in
            guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent) else { return nil }
            let title = open[id]?.file.title ?? (try? JSONDecoder().decode(EaselFile.self, from: Data(contentsOf: f)))?.title ?? ""
            return (id, title.isEmpty ? String(localized: "Untitled Easel") : title, (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        .sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
    }

    /// Throws every easel on this Mac away, with its pictures. A folder of your own is let go first, and left as it is.
    static func deleteAll() {
        EaselCloud.shared.stop()
        for e in open.values { e.leave(); e.saving?.cancel(); e.file = EaselFile(); e.saving?.cancel(); e.pictures = [:] }
        open = [:]
        try? FileManager.default.removeItem(at: home)
    }

    private func scheduleSave() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        saving?.cancel(); saving = nil
        // Only a change counts as one: the date says when it was last worked on.
        guard !isGone, file != saved, !file.items.isEmpty || !file.title.isEmpty || FileManager.default.fileExists(atPath: path.path), let data = try? JSONEncoder().encode(file) else { return }
        try? FileManager.default.createDirectory(at: Self.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: path, options: .atomic)) != nil else { return }
        saved = file
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        EaselCloud.shared.soon()
        EaselChanges.shared.note()
    }

    // MARK: Changing

    /// One step for ⌘Z.
    func change(_ edit: (inout EaselFile) -> Void) {
        let before = file
        var new = file
        edit(&new)
        Self.arrange(&new)
        file = new
        if file != before { registerUndo(before) }
    }

    /// Changes one thing while something is being dragged; the whole drag is one step for ⌘Z.
    func change(_ id: UUID, isDone: Bool, _ edit: (inout EaselItem) -> Void) { change([id], isDone: isDone, edit) }
    func change(_ ids: Set<UUID>, isDone: Bool, _ edit: (inout EaselItem) -> Void) {
        if changing == nil { changing = file }
        var f = file
        for i in f.items.indices where ids.contains(f.items[i].id) { edit(&f.items[i]) }
        file = f
        if isDone, let before = changing { changing = nil; if before != file { registerUndo(before) } }
    }

    /// Puts back only what this step changed, so undoing yours leaves what someone else did since.
    func registerUndo(_ before: EaselFile) {
        let after = file
        let old = Dictionary(before.items.map { ($0.id, $0) }) { a, _ in a }, new = Dictionary(after.items.map { ($0.id, $0) }) { a, _ in a }
        defer { countSteps() }
        let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        let order = before.items.map(\.id), moved = order != after.items.map(\.id), title = before.title != after.title ? before.title : nil
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        undo.registerUndo(withTarget: self) { e in
            MainActor.assumeIsolated {
                let now = e.file
                var f = now
                for id in changed {
                    if let was = old[id] {
                        if let i = f.items.firstIndex(where: { $0.id == id }) { f.items[i] = was } else { f.items.insert(was, at: min(order.firstIndex(of: id) ?? 0, f.items.count)) }
                    } else { f.items.removeAll { $0.id == id } }
                }
                if moved {
                    let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
                    f.items = f.items.enumerated().sorted { (place[$0.element.id] ?? order.count + $0.offset) < (place[$1.element.id] ?? order.count + $1.offset) }.map(\.element)
                }
                if let title { f.title = title }
                e.file = f
                e.registerUndo(now)
            }
        }
    }

    /// For the buttons.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private func countSteps() { canUndo = undo.canUndo; canRedo = undo.canRedo }
    func undoStep() { if undo.canUndo { undo.undo(); countSteps() } }
    func redoStep() { if undo.canRedo { undo.redo(); countSteps() } }

    func update(_ id: UUID, _ edit: (inout EaselItem) -> Void) {
        guard let i = file.items.firstIndex(where: { $0.id == id }) else { return }
        edit(&file.items[i])
    }

    func add(_ item: EaselItem) {
        change { $0.items.append(item) }
        selection = item.id
        if item.kind.hasPicture { live?.sendPicture(item.id) }
    }

    /// The pictures stay on disk until the easel itself goes, so Undo can bring one back.
    func remove(_ ids: Set<UUID>, withContents: Bool = false) {
        let gone = withContents ? reach(ids) : ids
        change { $0.items.removeAll { gone.contains($0.id) || $0.from.map(gone.contains) == true || $0.to.map(gone.contains) == true } }
        if let s = selection, gone.contains(s) { selection = nil }
        picked.subtract(gone)
    }

    func bringForward(_ id: UUID) {
        guard file.items.last?.id != id else { return }
        change { f in if let i = f.items.firstIndex(where: { $0.id == id }) { f.items.append(f.items.remove(at: i)) } }
    }

    /// Room for something new: in the middle of the view, moved along when something is already there.
    func place(_ size: CGSize) -> CGRect {
        let middle = canvas(CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
        var at = CGPoint(x: middle.x - size.width / 2, y: middle.y - size.height / 2)
        while file.items.contains(where: { abs($0.x - at.x) < 16 && abs($0.y - at.y) < 16 }) { at.x += 32; at.y += 32 }
        return CGRect(origin: at, size: size)
    }

    func sendBack(_ id: UUID) {
        guard file.items.first?.id != id else { return }
        change { f in if let i = f.items.firstIndex(where: { $0.id == id }) { f.items.insert(f.items.remove(at: i), at: 0) } }
    }

    /// These, what goes along with them, and the lines between them. What was chosen comes first.
    private func whole(_ ids: Set<UUID>) -> [EaselItem] {
        let all = reach(ids), cards = file.items.filter { $0.kind != .link && all.contains($0.id) }
        return cards.filter { ids.contains($0.id) } + cards.filter { !ids.contains($0.id) }
            + file.items.filter { $0.kind == .link && $0.from.map(all.contains) == true && $0.to.map(all.contains) == true }
    }

    func duplicate(_ ids: Set<UUID>) { put(whole(ids), chosen: ids, from: self, by: CGSize(width: 24, height: 24)) }

    private struct Copied: Codable { var easel: UUID; var items: [EaselItem]; var chosen: Set<UUID>? }
    private static let copied = NSPasteboard.PasteboardType("com.orriginal.browsa.easel-items")

    /// For an easel, all of it; for other apps its words, address or picture.
    func copy(_ ids: Set<UUID>) {
        let items = whole(ids)
        guard let first = items.first, let data = try? JSONEncoder().encode(Copied(easel: self.id, items: items, chosen: ids)) else { return }
        let board = NSPasteboard.general, entry = NSPasteboardItem()
        entry.setData(data, forType: Self.copied)
        let words = first.url?.absoluteString ?? items.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        if !words.isEmpty { entry.setString(words, forType: .string) }
        if ids.count == 1, first.kind == .picture, let tiff = picture(first.id)?.tiffRepresentation { entry.setData(tiff, forType: .tiff) }
        board.clearContents()
        board.writeObjects([entry])
    }

    /// True when what was copied came from an easel.
    func pasteItems() -> Bool {
        guard let data = NSPasteboard.general.data(forType: Self.copied), let c = try? JSONDecoder().decode(Copied.self, from: data), let r = EaselPicked.around(c.items.filter { $0.kind != .link }) else { return false }
        // In the middle of what you see, a little aside when it's still where it was.
        let to = place(r.size)
        put(c.items, chosen: c.chosen ?? Set(c.items.prefix(1).map(\.id)), from: Easel.with(c.easel), by: CGSize(width: to.minX - r.minX, height: to.minY - r.minY))
        return true
    }

    /// The same cards again under new ids, with their pictures and files.
    private func put(_ items: [EaselItem], chosen: Set<UUID>, from: Easel, by d: CGSize) {
        guard !items.isEmpty else { return }
        let ids = Dictionary(items.map { ($0.id, UUID()) }) { a, _ in a }
        // A copy of a group is a group of its own.
        let groups = Dictionary(items.compactMap(\.group).map { ($0, UUID()) }) { a, _ in a }
        let new = items.map { old in
            var i = old
            i.id = ids[old.id]!; i.x += d.width; i.y += d.height
            // A copy of something in a column stays there; on another easel that column isn't.
            i.column = old.column.map { ids[$0] ?? $0 }
            i.group = old.group.flatMap { groups[$0] }
            i.from = old.from.flatMap { ids[$0] }; i.to = old.to.flatMap { ids[$0] }
            if let name = old.file, !name.contains("/") {
                let copy = i.id.uuidString + "." + (name as NSString).pathExtension
                try? FileManager.default.createDirectory(at: filePath(copy).deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                i.file = (try? FileManager.default.copyItem(at: from.filePath(name), to: filePath(copy))) == nil ? nil : copy
            }
            if old.kind.hasPicture, let p = from.picture(old.id) { keep(p, for: i.id) }
            return i
        }
        change { $0.items += new }
        select(Set(chosen.compactMap { ids[$0] }))
        for i in new where i.kind.hasPicture { live?.sendPicture(i.id) }
    }

    // MARK: Pages

    func picture(_ item: UUID) -> NSImage? {
        _ = pictureVersion
        if let p = pictures[item] { return p }
        let p = NSImage(contentsOf: picturePath(item))
        pictures[item] = p
        return p
    }

    func keep(_ image: NSImage, for item: UUID, isTheirs: Bool = false) {
        defer { if !isTheirs, file.items.contains(where: { $0.id == item }) { live?.sendPicture(item) } }
        pictures[item] = image
        pictureVersion += 1
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let path = picturePath(item)
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? png.write(to: path, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        EaselCloud.shared.soon()
    }

    func addPage(_ url: URL, title: String, browser: Browser, beside: Bool = false) {
        let size = CGSize(width: 480, height: 338)
        // From somewhere else, it goes next to everything instead of on top of it.
        let frame = beside ? bounds.map { CGRect(origin: CGPoint(x: $0.maxX + 40, y: $0.minY), size: size) } ?? place(size) : place(size)
        let item = EaselItem(kind: .page, x: frame.minX, y: frame.minY, w: frame.width, h: frame.height, text: title, url: url, by: EaselLive.me)
        add(item)
        refresh(item.id, browser: browser)
    }

    /// Loads the page out of sight and takes a new picture of it.
    func refresh(_ id: UUID, browser: Browser) {
        guard let url = file.items.first(where: { $0.id == id })?.url, !refreshing.contains(id) else { return }
        // Someone else put it there. Visiting it from here would show everyone what it looks like signed in as you.
        if live != nil, !isOwn(id) { browser.showToast(String(localized: "Only the person who added this page can update it")); return }
        refreshing.insert(id)
        let profile = browser.library.profile(for: browser.currentSpace.isPrivate ? browser.regularSpaces[0] : browser.currentSpace)
        Task {
            let image = await PageReader.picture(of: url, width: 1280, profile: profile, engine: browser.engine)
            refreshing.remove(id)
            guard let image else {
                browser.showToast(String(localized: "Couldn’t update \(URLNormalizer.displayHost(url))"))
                return
            }
            keep(image, for: id)
            update(id) { $0.taken = .now; $0.by = EaselLive.me }
        }
    }

    /// Pages older than ten minutes, when the easel is opened.
    func refreshOld(browser: Browser) {
        for i in file.items where i.kind == .page && isOwn(i.id) && (i.taken ?? .distantPast).timeIntervalSinceNow < -600 { refresh(i.id, browser: browser) }
    }

    func isOwn(_ id: UUID) -> Bool { file.items.first { $0.id == id }?.by.map { $0 == EaselLive.me } ?? true }

    // MARK: Together

    func share() { if live == nil { live = EaselLive(LiveInvite(board: id), isHost: true, easel: self) } }

    func join(_ invite: LiveInvite) {
        if live?.invite == invite { return }
        leave()
        live = EaselLive(invite, isHost: false, easel: self)
    }

    func leave(hostStopped: Bool = false) {
        guard let was = live else { return }
        live = nil
        was.close()
        if hostStopped { say?(String(localized: "The sharing stopped. This copy is yours.")) }
    }

    /// What the others did. No step for ⌘Z: that only takes back your own.
    func receive(_ new: EaselFile) {
        var new = new
        // Where a file is on this Mac was kept back from the others, so it isn't in what they send.
        for i in new.items.indices where new.items[i].isPointer == true { new.items[i].original = file.items.first { $0.id == new.items[i].id }?.original }
        guard new != file else { return }
        isReceiving = true
        withAnimation(.linear(duration: 0.05)) { file = new }
        isReceiving = false
        if let s = selection, !new.items.contains(where: { $0.id == s }) { selection = nil }
        if !picked.isEmpty { select(picked.intersection(new.items.map(\.id))) }
    }

    /// Pictures that came with the folder are read again.
    func arrived(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids { pictures[id] = nil }
        pictureVersion += 1
    }

    func receivePicture(_ data: Data, for item: UUID) {
        guard file.items.contains(where: { $0.id == item && $0.kind.hasPicture }), let rep = NSBitmapImageRep(data: data), rep.pixelsWide < 10_000, rep.pixelsHigh < 40_000,
              // A small file can unpack to gigabytes.
              rep.pixelsWide * rep.pixelsHigh < 60_000_000 else { return }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        keep(image, for: item, isTheirs: true)
    }

    func keepLive(_ data: Data) {
        try? FileManager.default.createDirectory(at: Self.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: livePath, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: livePath.path)
    }

    /// Only the one who changed something last makes it fit its words, or two Macs could go on correcting each other.
    func mayFit(_ id: UUID) -> Bool { live.map { $0.board.isMine(id) } ?? true }

    // MARK: Files

    /// A copy of the file with the easel, and a picture of its first page or frame.
    func addFile(_ url: URL, at p: CGPoint?) async -> Bool {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .image), let image = NSImage(contentsOf: url) { addPicture(image, name: "", at: p); return true }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return false }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 900, height: 900), scale: 2, representationTypes: .thumbnail)
        // One without a preview shows as its icon does in the Finder.
        let picture = (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage) ?? Self.iconPicture(url)
        let id = UUID(), name = id.uuidString + "." + url.pathExtension.lowercased()
        let to = filePath(name)
        try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? FileManager.default.copyItem(at: url, to: to)) != nil else { return false }
        let width: CGFloat = type.conforms(to: .movie) ? 320 : 220, ratio = picture.size.height / max(picture.size.width, 1)
        let f = frame(CGSize(width: width, height: width * ratio + 30), at: p)
        keep(picture, for: id)
        add(EaselItem(id: id, kind: .file, x: f.minX, y: f.minY, w: f.width, h: f.height, text: url.deletingPathExtension().lastPathComponent, file: name))
        return true
    }

    private static func iconPicture(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        return NSImage(size: NSSize(width: 440, height: 320), flipped: false) { r in
            NSColor(white: 0.96, alpha: 1).setFill(); r.fill()
            icon.draw(in: NSRect(x: r.midX - 90, y: r.midY - 90, width: 180, height: 180))
            return true
        }
    }

    /// Only where it is: nothing is copied, and it opens the file itself.
    func pointTo(_ url: URL, at p: CGPoint?) {
        let f = frame(CGSize(width: 240, height: 48), at: p)
        add(EaselItem(kind: .file, x: f.minX, y: f.minY, w: f.width, h: f.height, text: url.lastPathComponent, isPointer: true, original: url.path))
    }

    /// Another page of a PDF. No step for ⌘Z, like turning a page on paper.
    func turnPage(_ item: EaselItem, by n: Int) {
        guard let name = item.file, !name.contains("/"), name.hasSuffix(".pdf"), let doc = PDFDocument(url: filePath(name)) else { return }
        let to = min(max((item.page ?? 0) + n, 0), doc.pageCount - 1)
        guard to != item.page ?? 0, let page = doc.page(at: to) else { return }
        keep(page.thumbnail(of: CGSize(width: 1_200, height: 1_600), for: .cropBox), for: item.id)
        update(item.id) { $0.page = to }
    }

    func addPicture(_ image: NSImage, name: String, at p: CGPoint?) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let id = UUID(), f0 = min(1, 320 / image.size.width), f = frame(CGSize(width: image.size.width * f0, height: image.size.height * f0), at: p)
        keep(image, for: id)
        add(EaselItem(id: id, kind: .picture, x: f.minX, y: f.minY, w: f.width, h: f.height, text: name))
    }

    func frame(_ size: CGSize, at p: CGPoint?) -> CGRect {
        p.map { CGRect(x: $0.x - size.width / 2, y: $0.y - size.height / 2, width: size.width, height: size.height) } ?? place(size)
    }

    func openFile(_ item: EaselItem) -> Bool {
        if item.isPointer == true { return item.original.map { FileManager.default.fileExists(atPath: $0) && NSWorkspace.shared.open(URL(fileURLWithPath: $0)) } ?? false }
        // The name comes from here, but never let it lead anywhere else.
        guard let name = item.file, !name.contains("/") else { return false }
        let path = filePath(name)
        guard FileManager.default.fileExists(atPath: path.path) else { return false }
        // Something that would run is only shown: it may have come from someone else.
        if let t = UTType(filenameExtension: path.pathExtension), [.executable, .script, .application, .package].contains(where: t.conforms) || path.pathExtension.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([path]); return true }
        return NSWorkspace.shared.open(path)
    }

    /// Everything on it as a picture, with a margin. Nil when it's empty.
    func rendered() -> NSImage? {
        guard let all = bounds?.insetBy(dx: -40, dy: -40) else { return nil }
        let renderer = ImageRenderer(content: paper(all))
        renderer.scale = max(all.width, all.height) > 3_000 ? 1 : 2
        return renderer.nsImage
    }

    /// Part of it, as it goes on paper.
    func paper(_ all: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: NSColor(white: 0.97, alpha: 1))
            EaselLinks(easel: self).offset(x: -all.minX, y: -all.minY)
            ForEach(cards.filter { $0.kind != .comment }) { item in
                EaselItemContent(item: item, easel: self, isEditing: .constant(false))
                    .frame(width: item.w, height: item.h).rotationEffect(.degrees(item.turned))
                    .offset(x: item.x - all.minX, y: item.y - all.minY)
            }
        }
        .frame(width: all.width, height: all.height, alignment: .topLeading).clipped()
        .environment(\.colorScheme, .light)
    }

    /// Sections and then columns under everything else, so what's in one is always on top of it.
    var cards: [EaselItem] {
        file.items.filter { $0.kind == .section }.sorted { $0.w * $0.h > $1.w * $1.h } + file.items.filter { $0.kind == .column }
            + file.items.filter { ![.section, .column, .link].contains($0.kind) }
    }
}

extension Browser {
    func openEasel(_ id: UUID? = nil) {
        if let id, let open = library.allTabs.first(where: { EaselPage.id($0.url) == id }) { select(open); return }
        let easel = Easel.with(id ?? UUID())
        openBuiltIn(EaselPage.url(easel.id), title: easel.file.title.isEmpty ? String(localized: "New Easel") : easel.file.title)
    }

    /// The page in front, on the easel used last or a new one.
    func addPageToEasel() {
        guard let tab = currentTab, !tab.isPrivate, let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            showToast(String(localized: "Open a web page first")); return
        }
        let easel = Easel.with(Easel.list().first?.id ?? UUID())
        easel.addPage(url, title: tab.displayTitle, browser: self)
        easel.save()
        showToast(String(localized: "Added to the easel"), actions: [ToastAction(title: String(localized: "Show")) { [weak self] in self?.openEasel(easel.id) }])
    }
}
