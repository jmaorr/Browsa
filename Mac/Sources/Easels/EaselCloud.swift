import AppKit
import BrowserCore
import CryptoKit
import SwiftUI

/// A folder of your choice for the easels: in iCloud Drive, Dropbox, any other cloud drive, or on a disk. There's always
/// a working copy on this Mac as well, so a drive that's gone, a cloud that's slow or a file that isn't downloaded never
/// stands between you and an easel. The two are made the same again whenever either changes, and what was changed on
/// both sides is merged. An easel only leaves the folder when you move it to the Trash, and then it goes to the Trash too.
@MainActor @Observable
final class EaselCloud {
    static let shared = EaselCloud()

    enum State: Equatable { case off, busy, done, missing, failed, unreadable(Int) }
    private(set) var state = State.off
    /// Browsa's own folder inside the one that was picked.
    private(set) var folder: URL?

    nonisolated static let key = "easelFolder"
    nonisolated static let folderName = "Browsa Easels"
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var again = false
    /// What each easel and its copy looked like when they were last the same, so only what changed is read.
    @ObservationIgnored private var known: [UUID: [Mark?]] = [:]
    /// Goes up when another folder is picked, so an answer about the last one is thrown away.
    @ObservationIgnored private var turn = 0

    private init() {
        if let p = UserDefaults.standard.string(forKey: Self.key) { folder = URL(fileURLWithPath: p, isDirectory: true); begin() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { EaselCloud.shared.soon() } }
    }

    // MARK: Picking

    func pick(startingAt place: URL?, browser: Browser) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.directoryURL = place
        panel.prompt = String(localized: "Keep Easels Here")
        panel.message = String(localized: "Browsa makes a “\(Self.folderName)” folder in the one you pick. Anyone who can open that folder can open your easels.")
        panel.begin { if $0 == .OK, let u = panel.url, !self.use(u) { browser.showToast(String(localized: "Browsa can’t save in that folder")) } }
    }

    /// False when nothing can be written there.
    @discardableResult func use(_ picked: URL) -> Bool {
        let to = picked.lastPathComponent == Self.folderName ? picked : picked.appending(path: Self.folderName, directoryHint: .isDirectory), test = to.appending(path: ".browsa-\(UUID().uuidString)")
        guard !to.standardizedFileURL.path.hasPrefix(Easel.home.standardizedFileURL.path) else { return false }
        do {
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            try Data().write(to: test); try FileManager.default.removeItem(at: test)
        } catch { return false }
        if to != folder {
            forget()
            folder = to
            UserDefaults.standard.set(to.path, forKey: Self.key)
        }
        begin()
        return true
    }

    /// Only on this Mac again. Everything already is, and the folder is left as it was.
    func stop() {
        forget()
        folder = nil; state = .off
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// The last time was with the other folder, and says nothing about a new one.
    private func forget() {
        turn += 1
        watcher?.stop(); watcher = nil; timer?.cancel(); timer = nil; waiting?.cancel(); waiting = nil
        known = [:]
        try? FileManager.default.removeItem(at: Self.last)
    }

    private func begin() {
        guard let folder else { return }
        watcher?.stop()
        watcher = Watcher(folder) { [weak self] in Task { @MainActor in self?.soon() } }
        timer?.cancel()
        // Not every drive says when something changed.
        timer = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for: .seconds(30)); if !Task.isCancelled { self?.soon() } } }
        soon()
    }

    // MARK: Keeping the same

    func soon() {
        guard folder != nil, waiting == nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.waiting = nil
            await self.pass()
        }
    }

    private func pass() async {
        guard let folder else { return }
        if isRunning { again = true; return }
        isRunning = true
        let now = turn
        if state != .done { state = .busy }
        var bad = 0, failed = false
        defer {
            isRunning = false
            if again { again = false; soon() }
        }
        guard let ids = await Self.disk({ Self.ids(folder) }) else { if now == turn { state = .missing }; return }
        for id in ids where !Easel.gone.contains(id) {
            guard now == turn else { return }
            let marks = await Self.disk { Self.marks(id, folder) }
            // Open ones save themselves, and what's not saved yet comes with the next time.
            if known[id] == marks, !marks.isEmpty, marks.allSatisfy({ $0 != nil }) { continue }
            let mine = Easel.opened(id)?.file
            let result = await Self.disk { Self.merge(id, mine: mine, folder) }
            guard now == turn else { return }
            if Easel.gone.contains(id) { continue }
            switch result {
            case .nothing: break
            case .unreadable: bad += 1
            case .failed: failed = true
            case .gone: _ = Easel.trash(id)
            case .same(let was, let new, let pictures):
                Easel.settle(id, was: was, new: new, pictures: pictures)
                known[id] = await Self.disk { Self.marks(id, folder) }
                // Changed again in the meantime: not the same after all.
                if Easel.opened(id).map({ $0.file != new }) == true { known[id] = nil; again = true }
            }
        }
        guard now == turn else { return }
        state = failed ? .failed : bad > 0 ? .unreadable(bad) : .done
    }

    // MARK: Throwing one away

    /// From the folder to the Trash as well. What's left behind there is an empty file that tells your other Macs.
    func delete(_ id: UUID) {
        known[id] = nil
        guard let folder else { return }
        Self.queue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: Self.last.appending(path: id.uuidString + ".json"))
            guard fm.fileExists(atPath: folder.path) else { return }
            Self.write(Data(), folder.appending(path: id.uuidString + ".deleted"))
            for name in [id.uuidString + ".json", id.uuidString] where fm.fileExists(atPath: folder.appending(path: name).path) { try? fm.trashItem(at: folder.appending(path: name), resultingItemURL: nil) }
        }
    }

    func restore(_ id: UUID) {
        guard let folder else { return }
        Self.queue.async { try? FileManager.default.removeItem(at: folder.appending(path: id.uuidString + ".deleted")) }
        soon()
    }

    // MARK: On disk, away from the interface

    private nonisolated static let queue = DispatchQueue(label: "easel folder", qos: .utility)
    private nonisolated static func disk<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    /// Each easel as it was when both sides were last the same. On this Mac only.
    nonisolated static var last: URL { Easel.home.appending(path: "Last", directoryHint: .isDirectory) }

    struct Mark: Equatable, Sendable { var date: Date, size: Int }
    private nonisolated static func mark(_ u: URL) -> Mark? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: u.path), a[.type] as? FileAttributeType == .typeRegular, let d = a[.modificationDate] as? Date, let s = a[.size] as? Int else { return nil }
        return Mark(date: d, size: s)
    }
    private nonisolated static func marks(_ id: UUID, _ folder: URL) -> [Mark?] { let n = id.uuidString + ".json"; return FileManager.default.fileExists(atPath: folder.appending(path: id.uuidString + ".deleted").path) ? [] : [mark(Easel.home.appending(path: n)), mark(folder.appending(path: n))] }

    /// Every easel on either side. Nil when the folder isn't there: it's never made again, as that would look like a new, empty one.
    private nonisolated static func ids(_ folder: URL) -> [UUID]? {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue, let there = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        takeCopies(there, folder)
        let here = (try? fm.contentsOfDirectory(atPath: Easel.home.path)) ?? []
        return Array(Set((here + there).compactMap { $0.hasSuffix(".json") ? UUID(uuidString: String($0.dropLast(5))) : nil }))
    }

    private enum Merged: Sendable { case nothing, unreadable, failed, gone, same(was: EaselFile, new: EaselFile, pictures: Set<UUID>) }

    private nonisolated static func merge(_ id: UUID, mine open: EaselFile?, _ folder: URL) -> Merged {
        let name = id.uuidString + ".json", hereURL = Easel.home.appending(path: name), thereURL = folder.appending(path: name), lastURL = last.appending(path: name)
        let hasHere = FileManager.default.fileExists(atPath: hereURL.path), hasThere = FileManager.default.fileExists(atPath: thereURL.path)
        var here = open ?? EaselFile()
        if open == nil, hasHere {
            guard let data = try? Data(contentsOf: hereURL), let f = try? JSONDecoder().decode(EaselFile.self, from: data) else { return .unreadable }
            here = f
        }
        let base = (try? Data(contentsOf: lastURL)).flatMap { try? JSONDecoder().decode(EaselFile.self, from: $0) }
        let grave = folder.appending(path: id.uuidString + ".deleted")
        if FileManager.default.fileExists(atPath: grave.path) {
            guard hasHere || open != nil else { return .nothing }
            // Thrown away on another Mac. Here too, unless it's open or was changed here since: then it stays, for everyone.
            if open == nil, let base, base == here.sent { return .gone }
            guard (try? FileManager.default.removeItem(at: grave)) != nil else { return .failed }
        }
        var there: EaselFile?
        if hasThere {
            guard let data = read(thereURL) else { return .failed }
            // From a newer Browsa, perhaps. Not touched.
            guard let f = try? JSONDecoder().decode(EaselFile.self, from: data), f.isSound else { return .unreadable }
            there = f.sent
        }
        guard hasHere || hasThere || !here.items.isEmpty || !here.title.isEmpty else { return .nothing }
        let mine = here.sent
        var new = mine
        if let there { new = EaselFile.merged(base: base, mine: mine, theirs: there) }
        // Pictures first, so an easel never arrives before what's on it.
        guard let pictures = copyFiles(of: new, id, folder) else { return .failed }
        if new != there {
            guard let data = try? JSONEncoder().encode(new), write(data, thereURL) else { return .failed }
        }
        try? FileManager.default.createDirectory(at: last, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(new), (try? data.write(to: lastURL, options: .atomic)) != nil else { return .failed }
        return .same(was: here, new: new.with(originalsOf: here), pictures: pictures)
    }

    /// Only what's on the easel, the newest of the two. Answers with the pictures that came in, or nil when something couldn't be copied.
    private nonisolated static func copyFiles(of file: EaselFile, _ id: UUID, _ folder: URL) -> Set<UUID>? {
        let here = Easel.home.appending(path: id.uuidString, directoryHint: .isDirectory), there = folder.appending(path: id.uuidString, directoryHint: .isDirectory), fm = FileManager.default
        var came: Set<UUID> = [], isWhole = true
        for item in file.items {
            for name in [item.kind.hasPicture ? item.id.uuidString + ".png" : nil, item.file].compactMap({ $0 }) where !name.contains("/") && !name.hasPrefix(".") {
                let a = here.appending(path: name), b = there.appending(path: name), x = mark(a), y = mark(b)
                func copy(_ from: URL, _ to: URL) -> Bool {
                    guard let data = read(from), write(data, to) else { return false }
                    if let d = mark(from)?.date { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: to.path) }
                    return true
                }
                switch (x, y) {
                case (let x?, let y?):
                    if x.size == y.size, abs(x.date.timeIntervalSince(y.date)) < 2 { continue }
                    if x.date > y.date { if !copy(a, b) { isWhole = false } } else if copy(b, a) { came.insert(item.id) } else { isWhole = false }
                case (_?, nil): if !copy(a, b) { isWhole = false }
                case (nil, _?): if copy(b, a) { came.insert(item.id) } else { isWhole = false }
                // On its way still, or it was never there.
                case (nil, nil): break
                }
            }
        }
        return isWhole ? came : nil
    }

    /// A cloud that got two versions of a file at once keeps the second beside it, under a name of its own. That becomes
    /// an easel of its own too, so nothing in it is lost. Its id comes from its name, so every Mac makes the same one.
    private nonisolated static func takeCopies(_ names: [String], _ folder: URL) {
        let list = last.appending(path: "copies.json"), fm = FileManager.default
        var seen = (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        let before = seen
        for name in names where name.hasSuffix(".json") && name.count > 41 && !seen.contains(name) {
            guard let id = UUID(uuidString: String(name.prefix(36))), let data = read(folder.appending(path: name)), var file = try? JSONDecoder().decode(EaselFile.self, from: data), file.isSound else { continue }
            seen.insert(name)
            take(&file, of: id, name, folder)
        }
        for name in names where name.hasSuffix(".json") && name.count == 41 {
            let url = folder.appending(path: name)
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                guard let id = UUID(uuidString: String(name.prefix(36))), let data = try? Data(contentsOf: v.url), var file = try? JSONDecoder().decode(EaselFile.self, from: data), file.isSound else { continue }
                if take(&file, of: id, name + "\(v.modificationDate?.timeIntervalSince1970 ?? 0)", folder) { v.isResolved = true }
            }
        }
        guard seen != before else { return }
        try? fm.createDirectory(at: last, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(seen).write(to: list, options: .atomic)
    }

    @discardableResult private nonisolated static func take(_ file: inout EaselFile, of id: UUID, _ name: String, _ folder: URL) -> Bool {
        file = file.sent
        if let data = read(folder.appending(path: id.uuidString + ".json")), let now = try? JSONDecoder().decode(EaselFile.self, from: data), now.sent == file { return true }
        let h = Array(SHA256.hash(data: Data(name.utf8)))
        let new = UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15])), to = Easel.home.appending(path: new.uuidString + ".json")
        if FileManager.default.fileExists(atPath: to.path) { return true }
        file.title = String(localized: "\(file.title.isEmpty ? String(localized: "Untitled Easel") : file.title) (other copy)")
        // Its pictures are those of the first.
        for item in file.items {
            for n in [item.id.uuidString + ".png", item.file].compactMap({ $0 }) where !n.contains("/") && !n.hasPrefix(".") {
                guard let data = read(folder.appending(path: id.uuidString).appending(path: n)) else { continue }
                write(data, Easel.home.appending(path: new.uuidString).appending(path: n))
            }
        }
        guard let data = try? JSONEncoder().encode(file) else { return false }
        return write(data, to)
    }

    /// Waits for the cloud to bring it when it isn't on this Mac yet. Only real files: a link could lead anywhere.
    private nonisolated static func read(_ url: URL) -> Data? {
        guard mark(url) != nil else { return nil }
        var out: Data?, problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { out = try? Data(contentsOf: $0) }
        return out
    }
    @discardableResult private nonisolated static func write(_ data: Data, _ url: URL) -> Bool {
        var ok = false, problem: NSError?
        // Only an easel's own folder. If the one around it went away just now, a new one in its place would look like it, but empty.
        let parent = url.deletingLastPathComponent()
        if UUID(uuidString: parent.lastPathComponent) != nil { try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { ok = (try? data.write(to: $0, options: .atomic)) != nil }
        return ok
    }

    /// Tells when anything in the folder changes.
    private final class Watcher: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()
        private let changed: @Sendable () -> Void
        init(_ url: URL, _ changed: @escaping @Sendable () -> Void) { presentedItemURL = url; self.changed = changed; super.init(); NSFileCoordinator.addFilePresenter(self) }
        func stop() { NSFileCoordinator.removeFilePresenter(self) }
        func presentedItemDidChange() { changed() }
        func presentedSubitemDidChange(at url: URL) { changed() }
        func presentedSubitemDidAppear(at url: URL) { changed() }
    }
}

extension EaselFile {
    /// Without where files are on this Mac.
    var sent: EaselFile { var f = self; for i in f.items.indices { f.items[i].original = nil }; return f }

    func with(originalsOf old: EaselFile) -> EaselFile {
        var f = self
        let at = Dictionary(old.items.compactMap { i in i.original.map { (i.id, $0) } }) { a, _ in a }
        for i in f.items.indices where f.items[i].isPointer == true { f.items[i].original = at[f.items[i].id] }
        return f
    }

    static func merged(base: EaselFile?, mine: EaselFile, theirs: EaselFile) -> EaselFile {
        // Without a last time, a name says more than none.
        let title = base == nil && mine.title.isEmpty ? theirs.title : ThreeWay.value(base: base?.title, mine: mine.title, theirs: theirs.title)
        return EaselFile(title: title, items: ThreeWay.list(base: base?.items ?? [], mine: mine.items, theirs: theirs.items))
    }

    /// Made by someone else, perhaps: nothing on it so far away or so large that it can't be drawn.
    var isSound: Bool { items.count < 50_000 && items.allSatisfy { i in [i.x, i.y, i.w, i.h].allSatisfy { $0.isFinite && abs($0) < 1e7 } && i.w >= 0 && i.h >= 0 } }
}

extension Easel {
    /// After matching with the folder. What was done here in the meantime stays.
    static func settle(_ id: UUID, was: EaselFile, new: EaselFile, pictures: Set<UUID>) {
        if let e = opened(id) {
            let now = EaselFile.merged(base: was, mine: e.file, theirs: new)
            if now != e.file { e.receive(now); e.live?.changed(); e.save() }
            e.arrived(pictures)
        } else if new != was || !FileManager.default.fileExists(atPath: home.appending(path: id.uuidString + ".json").path) {
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let to = home.appending(path: id.uuidString + ".json")
            try? JSONEncoder().encode(new).write(to: to, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
            EaselChanges.shared.note()
        }
    }
}

// MARK: Showing it

/// A place easels can be kept, by its own name.
struct EaselPlace: Identifiable {
    let name: String, symbol: String, url: URL
    var id: String { url.path }

    /// The cloud drives that are set up on this Mac.
    static var clouds: [EaselPlace] {
        let home = FileManager.default.homeDirectoryForCurrentUser, fm = FileManager.default
        var all: [EaselPlace] = []
        let icloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        if fm.fileExists(atPath: icloud.path) { all.append(.init(name: "iCloud Drive", symbol: "icloud", url: icloud)) }
        let root = home.appending(path: "Library/CloudStorage", directoryHint: .isDirectory)
        for n in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where !n.hasPrefix(".") { all.append(.init(name: name(ofDrive: n), symbol: "cloud", url: root.appending(path: n, directoryHint: .isDirectory))) }
        let dropbox = home.appending(path: "Dropbox", directoryHint: .isDirectory)
        if !all.contains(where: { $0.name == "Dropbox" }), fm.fileExists(atPath: dropbox.path) { all.append(.init(name: "Dropbox", symbol: "cloud", url: dropbox)) }
        return all
    }

    /// "GoogleDrive-someone@example.com" is Google Drive.
    private static func name(ofDrive folder: String) -> String {
        let first = String(folder.prefix { $0 != "-" })
        return ["GoogleDrive": "Google Drive", "ProtonDrive": "Proton Drive", "pCloudDrive": "pCloud"][first] ?? first
    }

    /// What to call the folder that was picked.
    static func of(_ folder: URL) -> EaselPlace {
        let picked = folder.deletingLastPathComponent()
        if let c = clouds.first(where: { folder.path.hasPrefix($0.url.path + "/") }) { return EaselPlace(name: c.name, symbol: c.symbol, url: folder) }
        return EaselPlace(name: picked.lastPathComponent, symbol: "folder", url: folder)
    }
}

/// Where to: this Mac, a cloud drive that's set up here, or any folder.
struct EaselPlaceMenu: View {
    let browser: Browser
    var body: some View {
        let cloud = EaselCloud.shared, now = cloud.folder.map(EaselPlace.of)
        Toggle(isOn: Binding { now == nil } set: { _ in if now != nil { cloud.stop(); browser.showToast(String(localized: "Easels are kept on this Mac. The folder is left as it was")) } }) { Label("On This Mac", systemImage: "laptopcomputer") }
        ForEach(EaselPlace.clouds) { p in
            Toggle(isOn: Binding { now?.name == p.name } set: { _ in cloud.pick(startingAt: now?.name == p.name ? now?.url.deletingLastPathComponent() : p.url, browser: browser) }) { Label { Text(verbatim: p.name + "…") } icon: { Image(systemName: p.symbol) } }
        }
        Toggle(isOn: Binding { now?.symbol == "folder" } set: { _ in cloud.pick(startingAt: nil, browser: browser) }) { Label("Another Folder…", systemImage: "folder") }
        if let folder = cloud.folder {
            Divider()
            Button("Show in Finder", systemImage: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }
}

/// On the Easels page of the Library.
struct EaselPlaceRow: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        let cloud = EaselCloud.shared, now = cloud.folder.map(EaselPlace.of), isWrong = [.missing, .failed].contains(cloud.state)
        HStack(spacing: 12) {
            Image(systemName: isWrong ? "exclamationmark.triangle.fill" : now?.symbol ?? "laptopcomputer").font(.system(size: 14)).foregroundStyle(isWrong ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("Keep easels in").font(.system(size: 13, weight: .medium))
                detail(cloud.state).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Menu { EaselPlaceMenu(browser: browser) } label: { if let now { Text(verbatim: now.name) } else { Text("This Mac") } }.fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func detail(_ s: EaselCloud.State) -> Text {
        switch s {
        case .off: Text("Pick a cloud drive to have them on your other Macs too.")
        case .busy: Text("Matching with the folder…")
        case .done: Text("Up to date. There’s a copy on this Mac as well, so they work offline.")
        case .missing: Text("The folder can’t be found. Your easels are safe on this Mac, and go there when it’s back.")
        case .failed: Text("Some easels couldn’t be copied. They’re safe on this Mac, and Browsa keeps trying.")
        case .unreadable(let n): Text("\(n) easels can’t be read. They may be from a newer Browsa, and are left as they are.")
        }
    }
}
