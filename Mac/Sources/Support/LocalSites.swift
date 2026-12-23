import SwiftUI

/// A site running on this Mac gets a developer view by itself: its whole address in the address bar, and the
/// Developer panel and Web Inspector one click away. Settings › Advanced.
enum LocalSites {
    static let key = "developerModeOnLocalhost"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// localhost, names under .localhost and .test, and this Mac's own addresses. Whole names, so
    /// "localhost.example.com" isn't one.
    static func isLocal(_ url: URL?) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        if ["localhost", "::1", "0.0.0.0"].contains(host) || host.hasSuffix(".localhost") || host.hasSuffix(".test") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// "localhost:3000/cart?step=2"
    static func address(_ url: URL) -> String {
        var text = url.absoluteString
        for start in ["http://", "https://"] where text.lowercased().hasPrefix(start) { text.removeFirst(start.count) }
        return text.hasSuffix("/") && url.path == "/" ? String(text.dropLast()) : text
    }
}

/// In the address bar on a local site: what a developer reaches for.
struct LocalSiteMenu: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    var body: some View {
        Menu {
            if browser.library.workbench.isEnabled("developer") {
                Button("Developer Panel", systemImage: "hammer") { browser.showPanel("developer") }
            }
            Button("Web Inspector", systemImage: "curlybraces") { browser.showWebInspector() }
            Divider()
            Button("Copy Link", systemImage: "link") { browser.copyCurrentLink() }
            Button("Reload Without Cache", systemImage: "arrow.clockwise") { browser.currentController?.page.reloadFromOrigin() }
        } label: {
            Image(systemName: "hammer").font(.system(size: 12)).frame(width: 24, height: 24)
                .background(.primary.opacity(hovering ? 0.1 : 0), in: .rect(cornerRadius: 6, style: .continuous)).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help("Developer tools for this site")
        .accessibilityLabel(Text("Developer tools for this site"))
    }
}
