import AppKit
import SwiftUI
import WebKit
import ImageIO
import UniformTypeIdentifiers
import BrowserEngine

/// Websites as apps: File › Install Page as App… makes a small app of its own for the page's site, with
/// its own window, Dock icon and place in ⌘-Tab. The app is a copy of BrowsaWebApp (Mac/WebApp, shipped
/// in Contents/Helpers) with its own Info.plist and icon, in ~/Applications/Browsa Apps.
///
/// Each has sign-ins of its own, as macOS keeps website data per app.
@MainActor @Observable
final class WebApps {
    static let shared = WebApps()

    struct Installed: Identifiable, Equatable {
        let location: URL
        let name: String
        let start: URL
        let bundleID: String
        var id: String { location.path }
    }

    private(set) var installed: [Installed] = []

    /// The browser's own name, so a development build keeps its apps apart from the real one's.
    private static var browserName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Browsa"
    }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/\(browserName) Apps", directoryHint: .isDirectory)
    }

    static func canInstall(_ url: URL?) -> Bool {
        guard let url, url.host() != nil else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !Welcome.isWelcome(url) && !BuiltInPage.isOne(url)
    }

    func refresh() {
        let found = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        installed = found.filter { $0.pathExtension == "app" }.compactMap { location in
            // Read fresh each time: Bundle remembers what it first saw at a path.
            guard let data = try? Data(contentsOf: location.appending(path: "Contents/Info.plist")),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let start = (info["BrowsaWebAppURL"] as? String).flatMap(URL.init(string:)),
                  let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
            return Installed(location: location, name: location.deletingPathExtension().lastPathComponent, start: start, bundleID: bundleID)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func open(_ app: Installed) {
        NSWorkspace.shared.openApplication(at: app.location, configuration: .init())
    }

    /// To the Trash, so it can still be put back.
    func remove(_ app: Installed) async throws {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) { running.terminate() }
        try await NSWorkspace.shared.recycle([app.location])
        refresh()
    }

    func install(name: String, start: URL, icon: NSImage?) async throws -> Installed {
        guard let program = Bundle.main.url(forAuxiliaryExecutable: "BrowsaWebApp")
                ?? existing(Bundle.main.bundleURL.appending(path: "Contents/Helpers/BrowsaWebApp")) else { throw WebAppProblem.missingProgram }
        let icns = WebAppIcon.icns(from: icon, name: name)
        let bundle = WebAppBundle(name: name, start: start, browserID: Bundle.main.bundleIdentifier ?? "com.orriginal.browsa")
        let location = try await Task.detached { [folder = Self.folder] in try bundle.write(into: folder, program: program, icon: icns) }.value
        refresh()
        guard let app = installed.first(where: { $0.location.lastPathComponent == location.lastPathComponent }) else { throw WebAppProblem.notWritten }
        return app
    }

    private func existing(_ url: URL) -> URL? { FileManager.default.isExecutableFile(atPath: url.path) ? url : nil }
}

enum WebAppProblem: LocalizedError {
    case missingProgram, notWritten, exists(String), signing(String)

    var errorDescription: String? {
        switch self {
        case .missingProgram: String(localized: "This copy of the browser is missing the part that runs web apps.")
        case .notWritten: String(localized: "The app couldn’t be written to your Applications folder.")
        case .exists(let name): String(localized: "There’s already an app called “\(name)”. Choose another name, or remove that one first in Settings.")
        case .signing(let detail): String(localized: "The app couldn’t be signed for this Mac. \(detail)")
        }
    }
}

/// What a page says about itself as an app: its name, where it starts and its icon.
struct WebAppDetails {
    var name: String
    var start: URL
    var icon: NSImage?

    /// Read from the page: its web app manifest and icon links, then its title and favicon.
    @MainActor static func read(from web: WKWebView?, url: URL, title: String) async -> WebAppDetails {
        let site = url.host()?.replacingOccurrences(of: "www.", with: "", options: .anchored) ?? String(localized: "Web App")
        let fallbackName = title.isEmpty || title.count > 24 ? site : title
        var details = WebAppDetails(name: fallbackName, start: URL(string: "/", relativeTo: url)?.absoluteURL ?? url, icon: nil)
        var icons: [URL] = []
        if let web, let found = try? await web.callAsyncJavaScript(Self.script, in: nil, contentWorld: .world(name: "browsa.webapps")) as? [String: Any] {
            if let name = (found["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { details.name = name }
            // Only a start page on the same site: a manifest can't send the app somewhere else.
            if let start = (found["start"] as? String).flatMap(URL.init(string:)), start.host() == url.host(), WebApps.canInstall(start) { details.start = start }
            icons = (found["icons"] as? [String] ?? []).compactMap(URL.init(string:))
        }
        icons.append(contentsOf: [URL(string: "/apple-touch-icon.png", relativeTo: url)?.absoluteURL].compactMap { $0 })
        for icon in icons.prefix(6) {
            if let image = await load(icon) { details.icon = image; break }
        }
        return details
    }

    private static func load(_ url: URL) async -> NSImage? {
        guard ["http", "https", "data"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true, data.count < 8_000_000,
              let image = NSImage(data: data), image.isValid else { return nil }
        // Tiny ones look bad in the Dock; the letter drawn instead looks better.
        let pixels = image.representations.map(\.pixelsWide).max() ?? 0
        return pixels >= 48 || pixels == 0 ? image : nil
    }

    private static let script = """
    const abs = (u, base) => { try { return new URL(u, base || document.baseURI).href } catch { return null } };
    const size = s => Math.max(0, ...String(s || '').split(' ').map(x => parseInt(x) || 0));
    const meta = n => document.querySelector(`meta[name="${n}"], meta[property="${n}"]`)?.content || '';
    let name = meta('apple-mobile-web-app-title') || meta('application-name') || meta('og:site_name');
    let start = null, icons = [];
    const link = document.querySelector('link[rel="manifest"]');
    if (link) {
      try {
        const stop = new AbortController(); setTimeout(() => stop.abort(), 3000);
        const m = await (await fetch(link.href, { signal: stop.signal, credentials: link.crossOrigin === 'use-credentials' ? 'include' : 'same-origin' })).json();
        name = m.short_name || m.name || name;
        if (m.start_url) start = abs(m.start_url, link.href);
        icons = (m.icons || []).filter(i => !String(i.purpose || 'any').includes('monochrome'))
          .map(i => ({ url: abs(i.src, link.href), size: size(i.sizes) }));
      } catch {}
    }
    for (const l of document.querySelectorAll('link[rel~="apple-touch-icon"], link[rel="apple-touch-icon-precomposed"]'))
      icons.push({ url: abs(l.getAttribute('href')), size: size(l.sizes?.value) || 180 });
    for (const l of document.querySelectorAll('link[rel~="icon"]')) icons.push({ url: abs(l.getAttribute('href')), size: size(l.sizes?.value) || 16 });
    icons.sort((a, b) => b.size - a.size);
    return { name, start, icons: icons.map(i => i.url).filter(Boolean) };
    """
}

/// The app's icon: the site's own on a rounded tile, as Mac icons are, or its first letter.
enum WebAppIcon {
    @MainActor static func tile(from icon: NSImage?, name: String, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            // The Mac icon grid: the tile is 824 of 1024 points, its corners a little under a quarter of it.
            let tile = bounds.insetBy(dx: side * 100 / 1024, dy: side * 100 / 1024)
            let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
            NSColor.white.setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            if let icon {
                NSGraphicsContext.current?.imageInterpolation = .high
                // An icon that fills its square fills the tile; one with see-through edges sits inside it.
                let inset = fillsItsSquare(icon) ? 0 : tile.width * 0.14
                icon.draw(in: tile.insetBy(dx: inset, dy: inset), from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                NSGradient(starting: NSColor(srgbRed: 0.35, green: 0.42, blue: 0.95, alpha: 1),
                           ending: NSColor(srgbRed: 0.22, green: 0.26, blue: 0.72, alpha: 1))?.draw(in: tile, angle: -90)
                let letter = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased() as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: tile.width * 0.56, weight: .semibold),
                                                                 .foregroundColor: NSColor.white]
                let size = letter.size(withAttributes: attributes)
                letter.draw(at: NSPoint(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2), withAttributes: attributes)
            }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }

    private static func fillsItsSquare(_ icon: NSImage) -> Bool {
        guard let image = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        guard w > 8, h > 8, abs(w - h) <= max(1, w / 20) else { return false }
        // The middle of each side; corners may be rounded already.
        return [(w / 2, 1), (w / 2, h - 2), (1, h / 2), (w - 2, h / 2)].allSatisfy { (bitmap.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) > 0.9 }
    }

    @MainActor static func icns(from icon: NSImage?, name: String) -> Data? {
        let sides = [16, 32, 64, 128, 256, 512, 1024]
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.icns.identifier as CFString, sides.count, nil) else { return nil }
        for side in sides {
            guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            tile(from: icon, name: name, side: CGFloat(side)).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            guard let image = context.makeImage() else { return nil }
            CGImageDestinationAddImage(file, image, nil)
        }
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
