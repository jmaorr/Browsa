import BrowserCore
import SwiftUI

/// Browsa's own pages that live in a tab: the Library, chats, notes and easels. None has a web page behind it.
enum BuiltInPage {
    private static func kind(_ url: URL?) -> String? { url?.scheme == "browsa" ? url?.host() : nil }
    static func isOne(_ url: URL?) -> Bool { ["library", "whats-new", "chat", "note", "easel"].contains(kind(url) ?? "") }
    static func symbol(_ url: URL?) -> String {
        switch kind(url) {
        case "whats-new": "sparkle"
        case "chat": "bubble.left.and.text.bubble.right.fill"
        case "note": "note.text"
        case "easel": "scribble.variable"
        default: "square.grid.2x2.fill"
        }
    }
    static func title(_ url: URL?) -> String {
        switch kind(url) {
        case "whats-new": String(localized: "What’s New")
        case "chat": String(localized: "Chat")
        case "note": String(localized: "Scratchpad")
        case "easel": String(localized: "Easel")
        default: String(localized: "Library")
        }
    }
}

/// Why a page couldn't be saved as a file, in words for the person.
struct PageFileError: Error { let message: String }

extension Browser {
    @discardableResult
    func openBuiltIn(_ url: URL, title: String, select shouldSelect: Bool = true) -> BrowserTab {
        let space = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        let tab = library.insertTab(url: nil, in: space, for: self)
        tab.url = url
        tab.title = title
        if shouldSelect { select(tab) }
        library.scheduleSave()
        return tab
    }

    func openNote(beside: Bool = false) {
        guard Scratchpad.shared.isOn else { return openLibrary(Scratchpad.id) }
        let tab = openBuiltIn(NotePage.url(UUID()), title: String(localized: "Scratchpad"), select: !beside)
        if beside { putBeside(tab) }
    }

    /// A scratchpad page whose tab was closed, from its link. A new one if there's nothing written at that address.
    func openNote(at url: URL) {
        let text = NotePage.read(url)
        guard !text.isEmpty else { return openNote() }
        openBuiltIn(url, title: NotePage.title(of: text))
    }

    func putBeside(_ tab: BrowserTab) {
        if canSplit(with: tab) { withAnimation(Motion.snappy) { openInSplit(tab) } } else { select(tab) }
    }

    /// The whole page as a PDF in Downloads.
    func savePDF(of tab: BrowserTab) async throws -> URL {
        guard let data = await controller(for: tab).page.pdf(), !data.isEmpty else { throw PageFileError(message: String(localized: "Browsa couldn’t make a PDF of this page.")) }
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { throw PageFileError(message: String(localized: "There’s no Downloads folder.")) }
        let name = String(tab.displayTitle.replacing(/[\/:\\\n\r]+/, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).prefix(80))
        // Off the main thread: macOS can ask first whether Browsa may use Downloads, and the file waits for the answer.
        return try await Task.detached {
            var file = folder.appending(path: (name.isEmpty ? "Page" : name) + ".pdf")
            var n = 2
            while FileManager.default.fileExists(atPath: file.path) {
                file = folder.appending(path: "\(name.isEmpty ? "Page" : name) \(n).pdf")
                n += 1
            }
            try data.write(to: file, options: .withoutOverwriting)
            return file
        }.value
    }

    func saveCurrentPDF() {
        guard let tab = currentTab else { return }
        Task {
            do {
                let file = try await savePDF(of: tab)
                showToast(String(localized: "Saved \(file.lastPathComponent)"), actions: [ToastAction(title: String(localized: "Show")) { NSWorkspace.shared.activateFileViewerSelecting([file]) }])
            } catch { showToast((error as? PageFileError)?.message ?? String(localized: "Couldn’t save the page")) }
        }
    }
}
