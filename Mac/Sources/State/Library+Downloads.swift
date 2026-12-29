import AppKit
import BrowserCore
import BrowserEngine

/// Downloads beside the page: what happens when a file arrives and when it's finished, and
/// captures from the capture editor, which are saved to the same folder and shown in the same list.
extension Library {
    /// Settings › General: open Downloads beside the page when a download finishes. On unless turned off.
    nonisolated static let opensDownloadsKey = "openDownloadsWhenFinished"

    private var opensDownloadsWhenFinished: Bool {
        UserDefaults.standard.object(forKey: Self.opensDownloadsKey) as? Bool ?? true
    }

    /// Lists a download that has just started, and watches it to the end.
    func add(_ download: EngineDownload, from window: Browser?) {
        downloads.insert(download, at: 0)
        (window ?? activeWindow)?.showToast(String(localized: "Downloading \(download.filename)"))
        watch(download, from: window)
    }

    private func watch(_ download: EngineDownload, from window: Browser?) {
        withObservationTracking {
            _ = download.status
        } onChange: { [weak self, weak window] in
            Task { @MainActor in
                switch download.status {
                case .running: self?.watch(download, from: window)
                case .finished: self?.reveal(download, in: window)
                case .failed, .cancelled: break
                }
            }
        }
    }

    /// A file is ready: opens Downloads beside the page, so it's there to open or drag somewhere.
    /// Another tool showing in the panel (Notes, say) is left alone, and a toast says the file arrived.
    func reveal(_ download: EngineDownload, in window: Browser?) {
        guard let window = window ?? activeWindow else { return }
        if window.panel == "downloads" { return }
        if opensDownloadsWhenFinished, window.panel == nil {
            window.showPanel("downloads")
        } else {
            window.showToast(String(localized: "Downloaded \(download.filename)"),
                             actions: [ToastAction(title: String(localized: "Show")) { [weak window] in window?.showPanel("downloads") }])
        }
    }

    /// Writes a finished capture (a PNG or a PDF from the capture editor) to the Downloads folder as
    /// "Browsa Screenshot <date> at <time>" and lists it with the downloads. `sourceURL` is the page it's of;
    /// nil for a private tab, whose site isn't named in the list. Returns false when the file couldn't be written.
    @discardableResult
    func saveScreenshot(_ data: Data, fileExtension: String, sourceURL: URL?, in window: Browser?) -> Bool {
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            (window ?? activeWindow)?.showToast(String(localized: "Couldn't save the screenshot"))
            return false
        }
        let name = CaptureGeometry.filename(at: Date(), fileExtension: fileExtension) {
            FileManager.default.fileExists(atPath: folder.appending(path: $0).path)
        }
        let file = folder.appending(path: name)
        do {
            try data.write(to: file)
        } catch {
            (window ?? activeWindow)?.showToast(String(localized: "Couldn't save the screenshot"))
            return false
        }
        let item = EngineDownload(filename: name, sourceURL: sourceURL)
        item.fileURL = file
        item.progress = 1
        item.status = .finished
        downloads.insert(item, at: 0)
        reveal(item, in: window)
        return true
    }
}
