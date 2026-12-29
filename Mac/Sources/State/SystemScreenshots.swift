import AppKit
import BrowserEngine

/// Screenshots taken with macOS itself (⇧⌘3, ⇧⌘4, ⇧⌘5) show up in Downloads by themselves, ready to drag onto a page.
/// Spotlight says when there's a new one, wherever they're saved. It only tells an app about files in folders the app
/// may read, and macOS asks before an app reads the Desktop, where screenshots go: Downloads has a button for that, so
/// the question never comes unasked. The files stay where macOS put them. Settings › General › Downloads.
@MainActor @Observable
final class SystemScreenshots {
    static let shared = SystemScreenshots()
    nonisolated static let key = "listsSystemScreenshots"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Screenshots go to a folder macOS asks about, and it hasn't asked yet.
    private(set) var needsToAsk = false
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var listed: Set<String> = []
    private static let askedKey = "askedForScreenshotFolder"

    /// Where macOS saves screenshots: the Desktop unless it was changed in ⇧⌘5 › Options.
    private static var folder: URL {
        let set = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String
        return URL(filePath: ((set ?? "~/Desktop") as NSString).expandingTildeInPath)
    }

    private static var isProtected: Bool {
        ["Desktop", "Documents", "Library/Mobile Documents"].contains { folder.path.hasPrefix(URL.homeDirectory.appending(path: $0).path) }
    }

    /// Reading the folder makes macOS ask, once. Then looks again, now that Spotlight may answer.
    func ask() {
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        needsToAsk = false
        let folder = Self.folder
        Task {
            // The question holds up whoever reads the folder until it's answered.
            await Task.detached { _ = try? FileManager.default.contentsOfDirectory(atPath: folder.path) }.value
            stop()
            apply()
        }
    }

    /// "Not Now": the row goes, and Settings can bring it back by switching this off and on.
    func dismiss() {
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        needsToAsk = false
    }

    private func stop() {
        query?.stop(); query = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
    }

    func start(library: Library) {
        self.library = library
        apply()
    }

    /// Starts or stops looking, to match the setting.
    func apply() {
        if !Self.isOn {
            stop()
            needsToAsk = false
            UserDefaults.standard.removeObject(forKey: Self.askedKey)
            return
        }
        needsToAsk = Self.isProtected && !UserDefaults.standard.bool(forKey: Self.askedKey)
        guard query == nil else { return }
        let q = NSMetadataQuery()
        // Only those taken from now on: never the ones already on this Mac.
        q.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1 AND kMDItemFSCreationDate > %@", Date.now as NSDate)
        q.searchScopes = [NSMetadataQueryLocalComputerScope]
        q.notificationBatchingInterval = 0.5
        for name in [Notification.Name.NSMetadataQueryDidUpdate, .NSMetadataQueryDidFinishGathering] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            })
        }
        q.start()
        query = q
    }

    private func look() {
        guard let query, let library else { return }
        query.disableUpdates()
        let paths = (0..<query.resultCount).compactMap { (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
        query.enableUpdates()
        for path in paths where !listed.contains(path) {
            listed.insert(path)
            let file = URL(filePath: path)
            guard !library.downloads.contains(where: { $0.fileURL == file }) else { continue }
            let item = EngineDownload(filename: file.lastPathComponent, sourceURL: nil)
            item.fileURL = file
            item.progress = 1
            item.status = .finished
            // No toast and no panel: macOS shows its own thumbnail of it.
            library.downloads.insert(item, at: 0)
        }
    }
}
