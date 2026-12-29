#if os(macOS)
import AppKit
import Testing
@testable import WebKitEngine

/// The order of a page's right-click menu, with Browsa's own Add Note in it.
@MainActor
@Suite struct PageMenuTests {
    /// A menu as WebKit hands it over: its own identifiers, and "-" for a separator.
    private func arranged(_ names: [String], adding: [String] = ["Add Note"]) -> [String] {
        let menu = NSMenu()
        for name in names {
            guard name != "-" else { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + name)
            menu.addItem(item)
        }
        PageMenuItems.arrange(menu, adding: adding.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") })
        return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    @Test func aLinkStartsWithOpenInNewTabAndEndsWithAddNote() {
        #expect(arranged(["OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "-", "ShareMenu", "-", "InspectElement"])
            == ["OpenLinkInNewWindow", "OpenLink", "CopyLink", "DownloadLinkedFile", "Add Note", "-", "ShareMenu", "-", "InspectElement"])
    }

    @Test func aLinkedImageKeepsItsOwnGroup() {
        #expect(arranged(["OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "-", "OpenImageInNewWindow", "DownloadImage", "CopyImage"])
            == ["OpenLinkInNewWindow", "OpenLink", "CopyLink", "DownloadLinkedFile", "Add Note", "-", "OpenImageInNewWindow", "DownloadImage", "CopyImage"])
    }

    @Test func aLinkIsReorderedWithNothingToAdd() {
        #expect(arranged(["OpenLink", "OpenLinkInNewWindow", "CopyLink"], adding: []) == ["OpenLinkInNewWindow", "OpenLink", "CopyLink"])
    }

    @Test func elsewhereAddNoteComesAfterTheMainItems() {
        #expect(arranged(["GoBack", "Reload", "-", "InspectElement"]) == ["GoBack", "Reload", "-", "Add Note", "-", "InspectElement"])
        #expect(arranged(["LookUp", "-", "SearchWeb", "-", "Copy", "-", "ShareMenu"])
            == ["LookUp", "-", "SearchWeb", "-", "Copy", "-", "Add Note", "-", "ShareMenu"])
        #expect(arranged(["Reload"]) == ["Reload", "-", "Add Note"])
        #expect(arranged([]) == ["Add Note"])
    }

    @Test func nothingChangesWithNothingToAdd() {
        #expect(arranged(["GoBack", "Reload", "-", "InspectElement"], adding: []) == ["GoBack", "Reload", "-", "InspectElement"])
    }
}
#endif
