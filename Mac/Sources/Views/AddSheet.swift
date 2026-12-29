import SwiftUI
import AppKit
import Extensibility

// The sheet that asks before something is added to Browsa, or before an extension gets more: an icon and a question,
// what it can do in plain words, and two large buttons. Extensions, plugins and packs all use these parts.

/// The icon, the question and a line about where it comes from, centred.
struct AddSheetHeader<Icon: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let icon: Icon

    var body: some View {
        VStack(spacing: 6) {
            icon.padding(.bottom, 4)
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The card with what it can do. As tall as its words, and scrolls once they run long.
struct AddSheetCard<Content: View>: View {
    var maxHeight: CGFloat = 280
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) { content }
            ScrollView { VStack(alignment: .leading, spacing: 0) { content } }
                .scrollIndicators(.visible).frame(minHeight: 180)
        }
        .frame(maxHeight: maxHeight)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
    }
}

/// What something can do, a line each, under a heading.
struct AbilityList: View {
    let title: String
    let lines: [PermissionSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).fontWeight(.medium).foregroundStyle(.secondary)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: line.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.text).fixedSize(horizontal: false, vertical: true)
                        if !line.sites.isEmpty {
                            Text(line.sites.joined(separator: "\n"))
                                .font(.caption).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// No on the left, yes on the right. Return says yes, unless the sheet can appear while you're typing.
struct AddSheetButtons: View {
    let no: String
    let yes: String
    var returnSaysNo = false
    let answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if returnSaysNo {
                Button { answer(false) } label: { Text(no).frame(maxWidth: .infinity) }
                    .buttonStyle(.glass).keyboardShortcut(.defaultAction)
                Button { answer(true) } label: { Text(yes).frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
            } else {
                Button { answer(false) } label: { Text(no).frame(maxWidth: .infinity) }
                    .buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button { answer(true) } label: { Text(yes).frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .background {
            // One button can't have both keys, and Escape is always no.
            if returnSaysNo {
                Button("") { answer(false) }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            }
        }
    }
}

// MARK: - The sheets

/// "Add “Radar” to Browsa?", the first time a plugin is turned on.
struct AddPluginSheet: View {
    let plugin: PluginInfo
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            AddSheetHeader(title: String(localized: "Add \u{201C}\(plugin.title)\u{201D} to Browsa?"), detail: plugin.byline) {
                PluginIcon(plugin: plugin, size: 64)
            }
            Text(plugin.blurb)
                .font(.callout).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            AddSheetCard { AbilityList(title: String(localized: "It will"), lines: plugin.abilities) }
            Text(plugin.isByBrowsa ? String(localized: "You can turn it off in the Library at any time.")
                 : String(localized: "Made by \(plugin.author), checked by Browsa and part of the app. You can turn it off in the Library at any time."))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            AddSheetButtons(no: String(localized: "Not Now"), yes: String(localized: "Add Plugin"), answer: answer)
        }
        .padding(24)
        .frame(width: 400)
    }
}

/// The same for a pack: what each of its plugins will do.
struct AddPackSheet: View {
    let pack: PluginPack
    let answer: (Bool) -> Void
    /// Agents first: it can do the most, so it's never the one below the fold.
    private var plugins: [PluginInfo] {
        let all = pack.plugins.compactMap { LibraryCatalog.plugin($0) }
        return all.filter { $0.id == "agents" } + all.filter { $0.id != "agents" }
    }

    var body: some View {
        VStack(spacing: 16) {
            AddSheetHeader(title: String(localized: "Add the \(pack.title) to Browsa?"), detail: pack.blurb) {
                PackFan(pack: pack, size: 54)
            }
            // Tall enough that a third plugin shows, cut off, so it's clear there's more to scroll to.
            AddSheetCard(maxHeight: 340) {
                ForEach(plugins) { plugin in
                    if plugin.id != plugins.first?.id { Divider().padding(.horizontal, 14) }
                    AbilityList(title: "\(plugin.title) · \(plugin.byline)", lines: plugin.abilities)
                }
            }
            Text("Each one has its own switch in the Library.")
                .font(.caption).foregroundStyle(.secondary)
            AddSheetButtons(no: String(localized: "Not Now"), yes: String(localized: "Add Pack"), answer: answer)
        }
        .padding(24)
        .frame(width: 400)
    }
}

/// An extension asking for something it wasn't added with.
struct AllowMoreSheet: View {
    let name: String
    let icon: NSImage?
    let lines: [PermissionSummary]
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            AddSheetHeader(title: String(localized: "Allow \u{201C}\(name)\u{201D} to do more?"),
                           detail: String(localized: "It’s asking for something it wasn’t added with.")) {
                ExtensionIcon(image: icon, size: 64)
            }
            AddSheetCard { AbilityList(title: String(localized: "It wants to"), lines: lines) }
            Text("You can turn this off on its page in the Library.")
                .font(.caption).foregroundStyle(.secondary)
            // A question that appears while you're typing shouldn't be answered yes by accident.
            AddSheetButtons(no: String(localized: "Don’t Allow"), yes: String(localized: "Allow"), returnSaysNo: true, answer: answer)
        }
        .padding(24)
        .frame(width: 400)
    }
}

/// Shows one of these on a window and waits for the answer. AppKit's sheet rather than SwiftUI's, so it can be asked from
/// anywhere, and waits its turn when the window already has a sheet.
@MainActor
enum AskSheet {
    static func ask<Content: View>(in window: NSWindow?, @ViewBuilder _ content: (@escaping (Bool) -> Void) -> Content) async -> Bool {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        // A Space set to Light or Dark holds the window's content to it, and a sheet follows only the Mac.
        sheet.appearance = window?.contentView?.effectiveAppearance
        // Quitting Browsa isn't held up by a question.
        sheet.preventsApplicationTerminationWhenModal = false
        let answer: (Bool) -> Void = { [weak sheet, weak window] yes in
            guard let sheet else { return }
            let code: NSApplication.ModalResponse = yes ? .OK : .cancel
            if let window { window.endSheet(sheet, returnCode: code) } else { NSApp.stopModal(withCode: code) }
        }
        let host = NSHostingController(rootView: content(answer).followsReduceMotion())
        host.safeAreaRegions = []
        sheet.contentViewController = host
        sheet.setContentSize(host.view.fittingSize)
        guard let window else {
            sheet.center()
            defer { sheet.orderOut(nil) }
            return NSApp.runModal(for: sheet) == .OK
        }
        return await window.beginSheet(sheet) == .OK
    }
}
