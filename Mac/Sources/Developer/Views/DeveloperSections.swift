import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine
import UniformTypeIdentifiers

// MARK: - Media Thumbnail Cache

/// Caches thumbnails for media items that AsyncImage can't display
/// (SVG, WebP, AVIF, cross-origin images, Storyblok transformation URLs).
///
/// Uses native URLSession + NSImage instead of JavaScript canvas: no CORS
/// restrictions, no dependency on the page being loaded, and macOS decodes
/// WebP/AVIF/SVG natively. Images are downscaled to a max dimension.
@MainActor @Observable
final class MediaThumbnailCache {
    static let shared = MediaThumbnailCache()

    /// Decoded thumbnail images keyed by media URL.
    private var cache: [String: NSImage] = [:]
    /// URLs that failed to load — don't retry.
    private var failed: Set<String> = []
    /// URLs currently being loaded, to avoid duplicate work.
    private var inFlight: Set<String> = []

    /// Returns the cached thumbnail, or nil if not yet loaded or failed.
    func thumbnail(for url: String) -> NSImage? {
        cache[url]
    }

    /// True when this URL already failed — show placeholder instead of spinner.
    func hasFailed(_ url: String) -> Bool {
        failed.contains(url)
    }

    /// Lets an explicit Media refresh retry transient failures without discarding
    /// thumbnails that already loaded successfully.
    func retryFailed() {
        failed.removeAll()
    }

    /// Loads and caches a thumbnail natively if not already cached or failed.
    func ensureThumbnail(for url: String) async {
        guard cache[url] == nil, !failed.contains(url), !inFlight.contains(url) else { return }
        inFlight.insert(url)
        defer { inFlight.remove(url) }

        // Data URIs: decode directly, no network needed.
        if url.hasPrefix("data:") {
            if let image = Self.dataURLToImage(url) {
                cache[url] = downscaled(image)
            } else {
                failed.insert(url)
            }
            return
        }

        guard let urlObj = URL(string: url) else {
            failed.insert(url)
            return
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: urlObj)
            if let image = NSImage(data: data) {
                cache[url] = downscaled(image)
            } else {
                failed.insert(url)
            }
        } catch {
            failed.insert(url)
        }
    }

    func clear() {
        cache.removeAll()
        failed.removeAll()
        inFlight.removeAll()
    }

    /// Decodes a data URL (base64 or plain) into an NSImage.
    static func dataURLToImage(_ dataURL: String) -> NSImage? {
        guard let commaRange = dataURL.range(of: ",") else { return nil }
        let payload = String(dataURL[commaRange.upperBound...])
        // Check if base64-encoded (most data URIs are).
        if dataURL[dataURL.startIndex..<commaRange.lowerBound].contains(";base64") {
            guard let data = Data(base64Encoded: payload) else { return nil }
            return NSImage(data: data)
        }
        // Plain (URL-encoded) data URI — e.g. data:image/svg+xml,<svg>...
        guard let data = payload.removingPercentEncoding?.data(using: .utf8) else { return nil }
        return NSImage(data: data)
    }

    /// Downscales an image so its longest side is at most 160pt.
    private func downscaled(_ image: NSImage, maxSize: CGFloat = 160) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxSize / size.width, maxSize / size.height, 1)
        guard scale < 1 else { return image }
        let target = NSSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let scaled = NSImage(size: target)
        scaled.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: size),
                   operation: .sourceOver,
                   fraction: 1)
        scaled.unlockFocus()
        return scaled
    }
}

// MARK: - Media Thumbnail View

/// Displays a media thumbnail. Tries AsyncImage first (fast path for PNG/JPEG/GIF),
/// then falls back to a canvas-rendered thumbnail via JavaScript for formats
/// AsyncImage can't handle (SVG, WebP, AVIF, transformation URLs).
struct MediaThumbnailView: View {
    let item: MediaItem
    let cache = MediaThumbnailCache.shared

    @State private var asyncImageFailed = false

    /// Formats AsyncImage can't decode, or URLs it can't load.
    /// Skip the AsyncImage attempt entirely — it would hang in the loading phase.
    private var shouldSkipAsyncImage: Bool {
        let fmt = (item.format ?? "").lowercased()
        // SVG in any form — AsyncImage can't decode it.
        if item.kind == "svg" || fmt == "svg" || fmt == "svg+xml" { return true }
        // WebP/AVIF — AsyncImage may hang indefinitely in WebKit.
        if fmt == "webp" || fmt == "avif" { return true }
        // Data URIs that aren't plain raster formats AsyncImage handles.
        if item.url.hasPrefix("data:"), !["png", "jpeg", "jpg", "gif"].contains(fmt) { return true }
        return false
    }

    var body: some View {
        // GeometryReader gives the image an explicit cell-sized frame. A flexible
        // frame alone still lets large intrinsic SVG sizes influence the grid.
        GeometryReader { geo in
            ZStack {
                if let image = cache.thumbnail(for: item.url) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else if shouldSkipAsyncImage || asyncImageFailed {
                    placeholderOrProgress
                        .frame(width: geo.size.width, height: geo.size.height)
                        .task {
                            await cache.ensureThumbnail(for: item.url)
                        }
                } else {
                    AsyncImage(url: URL(string: item.url)) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .frame(width: geo.size.width, height: geo.size.height)
                        case .failure:
                            placeholderOrProgress
                                .frame(width: geo.size.width, height: geo.size.height)
                                .onAppear { asyncImageFailed = true }
                                .task { await cache.ensureThumbnail(for: item.url) }
                        default:
                            ProgressView().controlSize(.small)
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                    }
                }
            }
            .clipped()
        }
    }

    private var placeholderOrProgress: some View {
        Group {
            if cache.hasFailed(item.url) {
                // Load failed — show placeholder icon.
                placeholderIcon
            } else {
                // Load in progress.
                ProgressView().controlSize(.small)
            }
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: {
            switch item.kind {
            case "svg": "sparkles"
            case "video": "video"
            case "canvas": "square.dashed"
            case "icon": "app.dashed"
            default: "photo"
            }
        }())
        .font(.system(size: 24))
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Lightbox Image View

/// Full-size image for the lightbox. Loads data URIs and remote images natively,
/// then falls back to canvas conversion for formats NSImage cannot decode.
struct LightboxImageView: View {
    @Environment(Browser.self) private var browser
    let item: MediaItem
    let aspectRatio: CGFloat?
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    @State private var convertedImage: NSImage?
    @State private var isLoading = false
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let image = convertedImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(aspectRatio ?? 1, contentMode: .fit)
                    .frame(maxWidth: min(maxWidth, 1200), maxHeight: maxHeight)
            } else if loadFailed {
                failedView
            } else {
                ProgressView()
                    .frame(width: 400, height: 300)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) { await loadImage() }
    }

    private var failedView: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Can't preview this media")
                .foregroundStyle(.secondary)
            Text("It may be cross-origin or in a format the browser can't display.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(width: 400, height: 300)
    }

    /// Loads natively first so data URIs and cross-origin images do not depend on
    /// AsyncImage or canvas CORS. Canvas is only the fallback for formats NSImage
    /// cannot decode but the page's browser can.
    private func loadImage() async {
        guard !isLoading, convertedImage == nil, !loadFailed else { return }
        isLoading = true
        defer { isLoading = false }

        if let image = await nativeImage() {
            convertedImage = image
            return
        }

        guard let page = browser.currentController?.page else {
            loadFailed = true
            return
        }
        let script = DeveloperMediaScripts.convertFormat(url: item.url, format: "png")
        guard let result = try? await page.evaluate(script, inWorld: "page") as? String,
              result.hasPrefix("data:image/"),
              let commaRange = result.range(of: ","),
              let data = Data(base64Encoded: String(result[commaRange.upperBound...])),
              let image = usableImage(NSImage(data: data)) else {
            loadFailed = true
            return
        }
        convertedImage = image
    }

    private func nativeImage() async -> NSImage? {
        if item.url.hasPrefix("data:") {
            return usableImage(MediaThumbnailCache.dataURLToImage(item.url))
        }
        guard let url = URL(string: item.url) else { return nil }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            return usableImage(NSImage(data: data))
        } catch {
            return nil
        }
    }

    private func usableImage(_ image: NSImage?) -> NSImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }
}

// MARK: - Media Gallery Section

/// Scrollable grid of all media on the page with preview, batch select, and download.
struct MediaGallerySection: View {
    @Environment(Browser.self) private var browser
    @Bindable var ui: DeveloperUI

    @State private var filter: MediaFilter = .all
    @State private var lightboxCloseHovered = false

    enum MediaFilter: String, CaseIterable {
        case all = "All"
        case images = "Images"
        case svg = "SVG"
        case video = "Video"
        case other = "Other"
        var title: String {
            switch self {
            case .all: String(localized: "All")
            case .images: String(localized: "Images")
            case .svg: "SVG"
            case .video: String(localized: "Video")
            case .other: String(localized: "Other")
            }
        }
    }

    /// Only the kinds this page has.
    private var kinds: [MediaFilter] { MediaFilter.allCases.filter { $0 == .all || !items($0).isEmpty } }

    private var filteredItems: [MediaItem] { items(filter) }

    private func items(_ filter: MediaFilter) -> [MediaItem] {
        switch filter {
        case .all: ui.mediaItems
        case .images: ui.mediaItems.filter { $0.kind == "image" || $0.kind == "background" }
        case .svg: ui.mediaItems.filter { $0.kind == "svg" }
        case .video: ui.mediaItems.filter { $0.kind == "video" }
        case .other: ui.mediaItems.filter { !["image", "background", "svg", "video"].contains($0.kind) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if ui.mediaItems.isEmpty {
                PanelEmptyState(title: String(localized: "No Media"), symbol: "photo.stack",
                                message: String(localized: "This page has no images or videos."))
            } else {
                HStack(spacing: 8) {
                    if kinds.count > 2 {
                        Picker("Show", selection: $filter) {
                            ForEach(kinds, id: \.self) { Text(verbatim: "\($0.title)  \(items($0).count)").tag($0) }
                        }
                        .labelsHidden().fixedSize().controlSize(.small)
                    } else {
                        Text(filteredItems.count.formatted()).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !ui.selectedMediaIDs.isEmpty {
                        Button("Download \(ui.selectedMediaIDs.count)") { downloadSelected() }
                            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                    }
                }
                .frame(height: 24)
                .padding(.horizontal, 12).padding(.bottom, 8)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 12) {
                        ForEach(filteredItems) { mediaGridItem($0) }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 16)
                }
                .scrollIndicators(.never)
            }
        }
        .onChange(of: ui.mediaItems.count) { if !kinds.contains(filter) { filter = .all } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $ui.lightboxItem) { item in
            lightbox(item)
        }
    }

    // MARK: Grid Item

    private func mediaGridItem(_ item: MediaItem) -> some View {
        let isSelected = ui.selectedMediaIDs.contains(item.id)
        return VStack(spacing: 5) {
            MediaThumbnailView(item: item)
                .padding(6)
                .frame(height: 76)
                .frame(maxWidth: .infinity)
                .panelCard(cornerRadius: 8)
                .overlay {
                    if isSelected { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(5) }
                }
            // The kind and the size; the rest is in the tooltip and the preview.
            VStack(spacing: 0) {
                Text(verbatim: item.formatBadge).font(.system(size: 11, weight: .medium))
                Text(verbatim: item.pixels).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .help(Text(verbatim: [item.displaySize, item.displayFileSize ?? "", item.scaleRatio ?? "", item.url.hasPrefix("data:") ? "" : item.url].filter { !$0.isEmpty }.joined(separator: "\n")))
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .onTapGesture {
            // ⌘-click picks several, as in Finder.
            if NSEvent.modifierFlags.contains(.command) || !ui.selectedMediaIDs.isEmpty {
                if isSelected { ui.selectedMediaIDs.remove(item.id) } else { ui.selectedMediaIDs.insert(item.id) }
            } else { ui.lightboxItem = item }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            Button("Preview") { ui.lightboxItem = item }
            Button("Copy URL") { copyURL(item) }
            Button("Copy Data URI") { copyDataURI(item) }
            Button(isSelected ? "Deselect" : "Select") {
                if isSelected { ui.selectedMediaIDs.remove(item.id) }
                else { ui.selectedMediaIDs.insert(item.id) }
            }
            Divider()
            Button("Download") { download(item) }
            if item.kind == "svg" {
                Button("Export as PNG") { exportSVGAsPNG(item) }
            }
            if item.kind == "canvas" {
                Button("Export Canvas as PNG") { exportCanvas(item, format: "png") }
                Button("Export Canvas as WebP") { exportCanvas(item, format: "webp") }
            }
            if let selector = item.selector {
                Button("Highlight on Page") {
                    highlightSelector(selector)
                }
            }
        }
    }

    // MARK: Lightbox

    private func lightbox(_ item: MediaItem) -> some View {
        let aspectRatio = itemAspectRatio(item)

        return VStack(spacing: 0) {
            // Top bar: traffic light close (left) + format info (center-left).
            HStack(spacing: 10) {
                // Red traffic light close button.
                Button {
                    ui.lightboxItem = nil
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.35, blue: 0.30))
                            .frame(width: 14, height: 14)
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color(red: 0.45, green: 0.05, blue: 0.03))
                            .opacity(lightboxCloseHovered ? 1 : 0)
                    }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .onAppear { lightboxCloseHovered = false }
                .onHover { lightboxCloseHovered = $0 }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.formatBadge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                    Text(item.displaySize)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.5)

            // Image — aspect ratio preserved, constrained to available space.
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    LightboxImageView(item: item, aspectRatio: aspectRatio, maxWidth: geo.size.width - 32, maxHeight: geo.size.height - 32)
                        .padding(16)
                }
            }
            .background(.black.opacity(0.05))

            Divider().opacity(0.5)

            // Bottom bar: URL (left) + actions (right).
            HStack(spacing: 10) {
                Text(item.url)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Spacer()

                Button("Copy URL") { copyURL(item) }
                    .buttonStyle(.glass)
                    .controlSize(.small)

                // Download with format options — single Menu using the system's
                // prominent button style, per Apple HIG. The Menu provides the
                // disclosure affordance natively; no custom backgrounds or
                // hand-tuned corner radii needed.
                Menu {
                    Button("Download Original") { download(item) }
                    Divider()
                    Button("Convert to PNG") { downloadConverted(item, format: "png") }
                    Button("Convert to JPEG") { downloadConverted(item, format: "jpeg") }
                    Button("Convert to WebP") { downloadConverted(item, format: "webp") }
                } label: {
                    Text("Download")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .help("Download or convert to a different format")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 500, minHeight: 400)
        .frame(idealWidth: 700, idealHeight: 600)
    }

    /// Computes the aspect ratio from the media item's dimensions.
    /// Returns nil when dimensions are unknown (SwiftUI then uses the image's own ratio).
    private func itemAspectRatio(_ item: MediaItem) -> CGFloat? {
        let w = item.naturalWidth ?? item.width
        let h = item.naturalHeight ?? item.height
        guard let w, let h, w > 0, h > 0 else { return nil }
        return CGFloat(w) / CGFloat(h)
    }

    // MARK: Actions

    private func copyURL(_ item: MediaItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url, forType: .string)
        browser.showToast(String(localized: "Copied URL"))
    }

    private func download(_ item: MediaItem) {
        guard let url = URL(string: item.url) else { return }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                let suggestedName = response.suggestedFilename
                    ?? url.lastPathComponent
                    ?? "media.\(item.format ?? "bin")"
                await MainActor.run {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = suggestedName
                    panel.begin { result in
                        guard result == .OK, let target = panel.url else { return }
                        try? data.write(to: target)
                        browser.showToast(String(localized: "Saved \(suggestedName)"))
                    }
                }
            } catch {
                await MainActor.run {
                    browser.showToast(String(localized: "Download failed: \(error.localizedDescription)"))
                }
            }
        }
    }

    private func downloadSelected() {
        let items = ui.mediaItems.filter { ui.selectedMediaIDs.contains($0.id) }
        for item in items {
            download(item)
        }
        ui.selectedMediaIDs = []
    }

    /// Downloads an image converted to a different format via canvas.
    private func downloadConverted(_ item: MediaItem, format: String) {
        guard let page = browser.currentController?.page else {
            browser.showToast(String(localized: "No page available for conversion"))
            return
        }

        Task { @MainActor in
            let script = DeveloperMediaScripts.convertFormat(url: item.url, format: format)
            guard let result = try? await page.evaluate(script, inWorld: "page") as? String,
                  result.hasPrefix("data:image/") else {
                browser.showToast(String(localized: "Conversion failed — image may be cross-origin"))
                return
            }

            // Strip the data URL prefix and decode base64.
            guard let commaRange = result.range(of: ","),
                  let data = Data(base64Encoded: String(result[commaRange.upperBound...])) else {
                browser.showToast(String(localized: "Couldn't decode converted image"))
                return
            }

            let ext = format == "jpeg" ? "jpg" : format
            let baseName = (item.url as NSString).lastPathComponent
                .components(separatedBy: ".").dropLast().joined(separator: ".")
            let filename = "\(baseName.isEmpty ? "image" : baseName).\(ext)"

            let panel = NSSavePanel()
            panel.nameFieldStringValue = filename
            panel.begin { response in
                guard response == .OK, let target = panel.url else { return }
                try? data.write(to: target)
                browser.showToast(String(localized: "Saved as \(format.uppercased())"))
            }
        }
    }

    private func exportSVGAsPNG(_ item: MediaItem) {
        guard let page = browser.currentController?.page else { return }
        let width = item.naturalWidth ?? item.width ?? 512
        let height = item.naturalHeight ?? item.height ?? 512

        Task { @MainActor in
            do {
                let script = DeveloperMediaScripts.svgToPNG(
                    svgDataURI: item.url,
                    width: width,
                    height: height
                )
                guard let result = try await page.evaluate(script, inWorld: "page") as? String,
                      result.hasPrefix("data:image/png") else {
                    browser.showToast(String(localized: "SVG → PNG conversion failed"))
                    return
                }

                // Strip the data URI prefix and decode base64.
                let base64 = result.replacingOccurrences(of: "data:image/png;base64,", with: "")
                guard let data = Data(base64Encoded: base64) else {
                    browser.showToast(String(localized: "Couldn't decode PNG data"))
                    return
                }

                let panel = NSSavePanel()
                panel.nameFieldStringValue = "exported-\(width)x\(height).png"
                panel.allowedContentTypes = [.png]
                panel.begin { response in
                    guard response == .OK, let target = panel.url else { return }
                    try? data.write(to: target)
                    browser.showToast(String(localized: "Saved PNG (\(width)×\(height))"))
                }
            } catch {
                browser.showToast(String(localized: "Export failed: \(error.localizedDescription)"))
            }
        }
    }

    /// Copy the media item's data URI to the clipboard.
    private func copyDataURI(_ item: MediaItem) {
        if item.url.hasPrefix("data:") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.url, forType: .string)
            browser.showToast(String(localized: "Copied data URI"))
        } else {
            // For remote URLs, fetch and convert to data URI.
            guard let page = browser.currentController?.page else { return }
            Task { @MainActor in
                let script = DeveloperMediaScripts.fetchAsBase64(url: item.url)
                if let result = try? await page.evaluate(script, inWorld: "page") as? String,
                   result.hasPrefix("data:") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result, forType: .string)
                    browser.showToast(String(localized: "Copied data URI"))
                } else {
                    browser.showToast(String(localized: "Couldn't fetch as data URI (CORS?)"))
                }
            }
        }
    }

    /// Export a canvas element as PNG or WebP.
    private func exportCanvas(_ item: MediaItem, format: String) {
        guard let page = browser.currentController?.page,
              let selector = item.selector else { return }

        Task { @MainActor in
            let script = DeveloperMediaScripts.canvasToDataURL(
                selector: selector,
                format: format
            )
            if let result = try? await page.evaluate(script, inWorld: "page") as? String,
               result.hasPrefix("data:image/") {
                let base64 = result.components(separatedBy: ",").last ?? ""
                guard let data = Data(base64Encoded: base64) else { return }

                let ext = format == "webp" ? "webp" : "png"
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "canvas-export.\(ext)"
                panel.begin { response in
                    guard response == .OK, let target = panel.url else { return }
                    try? data.write(to: target)
                    browser.showToast(String(localized: "Saved canvas as \(ext.uppercased())"))
                }
            } else {
                browser.showToast(String(localized: "Canvas export failed (tainted canvas?)"))
            }
        }
    }

    private func highlightSelector(_ selector: String) {
        guard let page = browser.currentController?.page else { return }
        Task { @MainActor in
            _ = try? await page.evaluate(
                DeveloperExtendedScripts.highlight(selector: selector),
                inWorld: "page"
            )
        }
    }
}

// MARK: - Color Picker Section

/// Eyedropper-style color picker with format switching and session history.
///
/// Uses WKWebView.takeSnapshot() to capture the visible page, then samples pixels
/// at the cursor location. This works around the lack of a native NSColorPanel
/// eyedropper inside a WKWebView context.
struct ColorPickerSection: View {
    @Environment(Browser.self) private var browser
    @Bindable var ui: DeveloperUI

    @State private var hoverPosition: CGPoint?
    @State private var sampledColor: DevColor?
    @State private var snapshotImage: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(ui.isPicking ? "Cancel" : "Pick a Colour", systemImage: ui.isPicking ? "xmark" : "eyedropper") {
                    if ui.isPicking { stopPicking() } else { startPicking() }
                }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.regular)
                    .help("Click anywhere on the page to take its colour. Esc cancels.")
                Spacer()
                Picker("Copy As", selection: $ui.pickerFormat) {
                    ForEach(DeveloperUI.ColorFormat.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize().controlSize(.small)
                .help("What a click copies")
            }
            if let color = sampledColor { currentSample(color) }
            if ui.pickedColors.count > 1 {
                HStack {
                    DevHeading("Picked Before")
                    Spacer()
                    PanelIconButton(symbol: "trash", help: String(localized: "Clear")) { ui.pickedColors = [] }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                    ForEach(ui.pickedColors.reversed()) { colorSwatch($0) }
                }
            }
        }
        // The lens belongs to this page and this button: without either, it goes.
        .onChange(of: browser.currentTab?.id) { stopPicking() }
        .onDisappear { stopPicking() }
    }

    @ViewBuilder private func currentSample(_ color: DevColor) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.color).frame(height: 48)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 1))
        DevRows {
            ForEach(color.allFormats, id: \.name) { DevRow(code: $0.name, $0.value, lines: 1) }
        }
    }

    private func colorSwatch(_ picked: PickedColor) -> some View {
        Button {
            sampledColor = picked.color
            copyFormat(picked.color)
        } label: {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(picked.color.color).frame(height: 30)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: formatValue(picked.color)))
    }

    private func formatValue(_ color: DevColor) -> String {
        switch ui.pickerFormat {
        case .hex: color.hex
        case .rgb: color.rgb
        case .hsl: color.hsl
        case .oklch: color.oklch
        }
    }

    private func copyFormat(_ color: DevColor) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(formatValue(color), forType: .string)
        browser.showToast(String(localized: "Copied \(formatValue(color))"))
    }

    // MARK: Picking

    @State private var pickerOverlay: ColorPickerOverlay?

    private func stopPicking() {
        pickerOverlay?.cancel()
        pickerOverlay = nil
        ui.isPicking = false
    }

    private func startPicking() {
        guard let page = browser.currentController?.page,
              let pageView = browser.currentController?.page?.view else {
            browser.showToast(String(localized: "No page to pick from"))
            return
        }

        ui.isPicking = true

        Task { @MainActor in
            // Take a snapshot of the visible page for pixel sampling.
            guard let snapshot = await page.snapshot(rect: nil) else {
                ui.isPicking = false
                browser.showToast(String(localized: "Couldn't capture the page"))
                return
            }
            // Stopped, or on another tab, before the picture was there.
            guard ui.isPicking, pageView.window != nil, browser.currentController?.page?.view === pageView else {
                ui.isPicking = false
                return
            }

            snapshotImage = snapshot

            // Present the transparent overlay over the web view.
            let overlay = ColorPickerOverlay()
            pickerOverlay = overlay

            overlay.present(
                over: pageView,
                snapshot: snapshot,
                onPick: { color, x, y, isLast in
                    sampledColor = color
                    let picked = PickedColor(color: color, x: x, y: y, pickedAt: Date())
                    ui.pickedColors.append(picked)
                    copyFormat(color)
                    if isLast { ui.isPicking = false; pickerOverlay = nil }
                },
                onCancel: {
                    ui.isPicking = false
                    pickerOverlay = nil
                }
            )
        }
    }
}

// MARK: - Responsive Viewer Section

/// Multi-viewport responsive testing with device presets.
struct ResponsiveViewerSection: View {
    @Environment(Browser.self) private var browser
    @Bindable var ui: DeveloperUI

    @State private var customWidth = 768
    @State private var customHeight = 1024

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                DevNote("Opens the page in a window of that size.")
                Spacer(minLength: 6)
                PanelIconButton(symbol: orientation == .portrait ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                                help: orientation == .portrait ? String(localized: "Turn Sideways") : String(localized: "Turn Upright"), size: 12) { toggleOrientation() }
                if !openPreviews.isEmpty {
                    Button("Close All") { closeAllPreviews() }.buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                }
            }
            ForEach(DevicePreset.Category.allCases, id: \.self) { category in
                VStack(alignment: .leading, spacing: 2) {
                    DevHeading(category == .mobile ? "Phones" : category == .tablet ? "Tablets" : "Computers")
                    ForEach(DevicePreset.presets.filter { $0.category == category }) { presetRow($0) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                DevHeading("Your Own")
                HStack(spacing: 6) {
                    sizeField("Width", $customWidth)
                    Text(verbatim: "×").foregroundStyle(.secondary)
                    sizeField("Height", $customHeight)
                    Spacer()
                    Button("Open") { applyCustomSize() }.buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                        .disabled(customWidth < 200 || customHeight < 200)
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 16)
    }

    private func sizeField(_ name: LocalizedStringKey, _ value: Binding<Int>) -> some View {
        TextField(name, value: value, format: .number.grouping(.never))
            .textFieldStyle(.plain).font(.system(size: 12)).monospacedDigit().multilineTextAlignment(.center)
            .frame(width: 58, height: 24)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 6, style: .continuous))
    }

    private func presetRow(_ preset: DevicePreset) -> some View {
        let turned = orientation == .landscape
        return DevButtonRow { applyPreset(preset) } label: {
            HStack(spacing: 8) {
                Image(systemName: categorySymbol(preset.category)).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18)
                Text(verbatim: preset.name).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 6)
                Text(verbatim: "\(turned ? preset.height : preset.width) × \(turned ? preset.width : preset.height)")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private func categorySymbol(_ category: DevicePreset.Category) -> String {
        switch category {
        case .mobile: "iphone"
        case .tablet: "ipad"
        case .desktop: "desktopcomputer"
        }
    }

    private func applyPreset(_ preset: DevicePreset) {
        ui.selectedPreset = preset
        openPreview(preset: preset)
    }

    private func applyCustomSize() {
        let preset = DevicePreset(
            id: "custom-\(customWidth)x\(customHeight)",
            name: "Custom \(customWidth)×\(customHeight)",
            width: customWidth,
            height: customHeight,
            dpr: 1,
            userAgent: nil,
            category: .desktop
        )
        ui.selectedPreset = preset
        openPreview(preset: preset)
    }

    // MARK: Preview Window

    @State private var orientation: CustomViewport.Orientation = .portrait
    @State private var openPreviews: [ResponsivePreviewWindow] = []

    private func openPreview(preset: DevicePreset) {
        guard let url = browser.currentTab?.url else {
            browser.showToast(String(localized: "No page to preview"))
            return
        }

        let library = browser.library

        if let preview = ResponsivePreviewWindow(
            url: url,
            preset: preset,
            library: library,
            orientation: orientation
        ) {
            openPreviews.append(preview)
            browser.showToast(String(localized: "Opened \(preset.name) preview (\(preset.width)×\(preset.height))"))
        } else {
            browser.showToast(String(localized: "Couldn't create preview window"))
        }
    }

    private func toggleOrientation() {
        orientation = orientation == .portrait ? .landscape : .portrait
        for preview in openPreviews {
            preview.toggleOrientation()
        }
    }

    private func closeAllPreviews() {
        for preview in openPreviews {
            preview.close()
        }
        openPreviews = []
        ResponsivePreviewWindow.closeAll()
        browser.showToast(String(localized: "Closed all previews"))
    }
}

// MARK: - Colour picker

/// A picture's pixels, copied once as plain sRGB, so looking one up costs nothing while the pointer moves.
struct PagePixels {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), w > 0, h > 0 else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        (width, height, self.bytes) = (w, h, bytes)
    }

    /// Nothing outside the picture.
    subscript(x: Int, y: Int) -> DevColor? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let i = (y * width + x) * 4
        return DevColor(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255, blue: Double(bytes[i + 2]) / 255, alpha: 1)
    }
}

/// A clear window over the page while you pick a colour: a lens takes the pointer's place.
/// Click picks, ⇧-click picks and goes on, scrolling zooms, the arrow keys move one pixel (ten with ⇧).
/// Esc stops it, and so does a click beside the page, another window or app, or a new size for the page's window.
@MainActor
final class ColorPickerOverlay {
    private var window: NSWindow?
    private var onPick: ((DevColor, Int, Int, Bool) -> Void)?
    private var onCancel: (() -> Void)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var didFinish = false
    private let model = Model()

    @MainActor @Observable
    final class Model {
        fileprivate(set) var pixels: PagePixels?
        /// Where the lens is, in the window's points; nil while the pointer is off the page.
        fileprivate(set) var point: CGPoint?
        fileprivate(set) var x = 0
        fileprivate(set) var y = 0
        /// Pixels across the lens. Odd, so one is in the middle.
        fileprivate(set) var across = 13
        /// Counts the picks, for the lens to answer each with a small press.
        fileprivate(set) var picks = 0
        var color: DevColor? { pixels?[x, y] }
        @ObservationIgnored fileprivate var size = CGSize.zero
        @ObservationIgnored private var isHidden = false

        func move(to p: CGPoint?) {
            hidePointer(p != nil)
            guard let p, let pixels, size.width > 0, size.height > 0 else { point = nil; return }
            point = CGPoint(x: min(max(p.x, 0), size.width - 0.01), y: min(max(p.y, 0), size.height - 0.01))
            x = Int(point!.x / size.width * CGFloat(pixels.width))
            y = Int(point!.y / size.height * CGFloat(pixels.height))
        }

        /// The middle of the pixel that many further on.
        fileprivate func step(_ dx: Int, _ dy: Int) {
            guard let pixels, point != nil else { return }
            let nx = min(max(x + dx, 0), pixels.width - 1), ny = min(max(y + dy, 0), pixels.height - 1)
            move(to: CGPoint(x: (CGFloat(nx) + 0.5) / CGFloat(pixels.width) * size.width, y: (CGFloat(ny) + 0.5) / CGFloat(pixels.height) * size.height))
        }

        /// NSCursor counts its hides, so each is undone once.
        fileprivate func hidePointer(_ hide: Bool) {
            guard hide != isHidden else { return }
            isHidden = hide
            if hide { NSCursor.hide() } else { NSCursor.unhide() }
        }
    }

    func present(over view: NSView, snapshot: CGImage, at start: CGPoint? = nil, onPick: @escaping (DevColor, Int, Int, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
        let inWindow = view.convert(view.bounds, to: nil)
        let frame = view.window?.convertToScreen(inWindow) ?? inWindow
        model.pixels = PagePixels(snapshot)
        model.size = frame.size

        let w = KeyPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.hidesOnDeactivate = false
        w.animationBehavior = .none
        w.collectionBehavior = [.fullScreenAuxiliary]
        let surface = Surface(rootView: ColorPickerOverlayView(model: model))
        surface.onMove = { [weak self] in self?.model.move(to: $0) }
        surface.onClick = { [weak self] in self?.pick() }
        w.contentView = surface
        window = w
        NSApp.activate(ignoringOtherApps: true)
        // On top of its own window only, and it moves along with it.
        view.window?.addChildWindow(w, ordered: .above)
        w.makeKeyAndOrderFront(nil)
        observe(NSWindow.didResignKeyNotification, of: w)
        if let parent = view.window {
            observe(NSWindow.didResizeNotification, of: parent)
            observe(NSWindow.willCloseNotification, of: parent)
        }
        observe(NSApplication.didResignActiveNotification, of: NSApp)
        // The lens is there at once if the pointer already is.
        let mouse = NSEvent.mouseLocation
        if let start { model.move(to: start) } else if frame.contains(mouse) { model.move(to: CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)) }

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.take(event) ? nil : event
        }
    }

    private func observe(_ name: Notification.Name, of object: AnyObject) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        })
    }

    /// A borderless window doesn't take the keyboard by itself, and without it Esc and the pointer's comings and goings can be missed.
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    /// Follows the pointer whatever window is in front, and takes the very first click.
    private final class Surface: NSHostingView<ColorPickerOverlayView> {
        var onMove: (CGPoint?) -> Void = { _ in }
        var onClick: () -> Void = {}
        private var area: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(a)
            area = a
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func mouseEntered(with event: NSEvent) { follow(event) }
        override func mouseMoved(with event: NSEvent) { follow(event) }
        override func mouseDragged(with event: NSEvent) { follow(event) }
        override func mouseExited(with event: NSEvent) { onMove(nil) }
        override func mouseDown(with event: NSEvent) { follow(event); onClick() }

        private func follow(_ event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            onMove(bounds.contains(p) ? CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y) : nil)
        }
    }

    var windowNumber: Int { window?.windowNumber ?? 0 }
    var isLensShown: Bool { model.point != nil }
    private var scrolled: CGFloat = 0

    private func take(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            // Beside the page: that click only stops it.
            guard event.window !== window || event.type == .rightMouseDown else { return false }
            cancel()
            return true
        }
        if event.type == .scrollWheel {
            guard event.window === window else { return false }
            scrolled += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)
            if abs(scrolled) >= 12 {
                let closer = scrolled > 0
                scrolled = 0
                model.across = min(max(model.across + (closer ? -2 : 2), 7), 27)
            }
            return true
        }
        let far = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: cancel()
        case 36, 76: pick()
        case 123: model.step(-far, 0)
        case 124: model.step(far, 0)
        case 125: model.step(0, far)
        case 126: model.step(0, -far)
        default: return false
        }
        return true
    }

    private func pick() {
        guard !didFinish, model.point != nil, let color = model.color else { return }
        let goesOn = NSEvent.modifierFlags.contains(.shift)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        model.picks += 1
        if !goesOn { finish() }
        onPick?(color, model.x, model.y, !goesOn)
    }

    func cancel() {
        guard !didFinish else { return }
        finish()
        onCancel?()
    }

    private func finish() {
        didFinish = true
        model.hidePointer(false)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        guard let w = window else { return }
        window = nil
        let parent = w.parent, hadKeys = w.isKeyWindow
        parent?.removeChildWindow(w)
        w.orderOut(nil)
        w.close()
        if hadKeys { parent?.makeKey() }
    }
}

/// The lens: the pixels around the pointer, in a ring of the colour in the middle, with its code beside it.
struct ColorPickerOverlayView: View {
    let model: ColorPickerOverlay.Model
    @State private var showsHint = true
    private static let lens: CGFloat = 148, ring: CGFloat = 9

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Nearly clear rather than clear: a click on a clear window falls through it.
                Color.black.opacity(0.001)
                if let point = model.point, let color = model.color {
                    let below = point.y + Self.lens / 2 + 52 < geo.size.height
                    lens(color)
                        .position(point)
                    label(color)
                        .position(x: min(max(point.x, 84), geo.size.width - 84), y: point.y + (below ? 1 : -1) * (Self.lens / 2 + 28))
                }
                if showsHint {
                    Text("Click to pick  ·  ⇧-click for more  ·  Scroll to zoom")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).frame(height: 32)
                        .liquidGlass(true, in: .capsule)
                        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 16)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(true)
        }
        .task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(Motion.snappy) { showsHint = false }
        }
    }

    private func lens(_ color: DevColor) -> some View {
        Canvas { context, size in
            guard let pixels = model.pixels else { return }
            let n = model.across, cell = size.width / CGFloat(n), half = n / 2
            for row in 0..<n {
                for column in 0..<n {
                    // A hair over its cell, so no seams show between them.
                    let r = CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell + 0.5, height: cell + 0.5)
                    let c = pixels[model.x - half + column, model.y - half + row]?.color ?? Color(white: 0.16)
                    context.fill(Path(r), with: .color(c))
                }
            }
            // The one you get.
            let middle = CGRect(x: CGFloat(half) * cell, y: CGFloat(half) * cell, width: cell, height: cell)
            context.stroke(Path(roundedRect: middle.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 3), with: .color(.black.opacity(0.45)), lineWidth: 1)
            context.stroke(Path(roundedRect: middle.insetBy(dx: -0.25, dy: -0.25), cornerRadius: 2), with: .color(.white), lineWidth: 1.5)
        }
        .frame(width: Self.lens, height: Self.lens)
        .clipShape(.circle)
        .overlay {
            Circle().strokeBorder(color.color, lineWidth: Self.ring)
            Circle().inset(by: Self.ring).strokeBorder(.black.opacity(0.18), lineWidth: 0.5)
            Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .phaseAnimator([1, 0.94, 1], trigger: model.picks) { $0.scaleEffect($1) } animation: { _ in .snappy(duration: 0.12) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func label(_ color: DevColor) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color.color).frame(width: 14, height: 14).overlay { Circle().strokeBorder(.white.opacity(0.35)) }
            Text(verbatim: color.hex).font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
        .padding(.leading, 9).padding(.trailing, 13).frame(height: 32)
        .foregroundStyle(.white)
        .background(.black.opacity(0.72), in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.18)) }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .fixedSize()
        .allowsHitTesting(false)
    }
}

// MARK: - Responsive Preview Window

/// A responsive preview window: loads the current page's URL in a new EnginePage
/// sized to a device preset, so media queries and responsive layouts actually apply.
///
/// Uses the same PageHost pattern as LittleWindow: the page view is wrapped in a
/// SwiftUI host view inside an NSHostingView, so layout and lifecycle are managed
/// properly rather than setting contentView directly.
@MainActor
final class ResponsivePreviewWindow: NSObject, NSWindowDelegate, EnginePageDelegate {
    let page: any EnginePage
    let preset: DevicePreset
    private weak var library: Library?
    private var window: NSWindow?
    private var didClose = false
    private var orientation: CustomViewport.Orientation

    /// Active preview windows, so the panel can close them all on demand.
    static var active: [ResponsivePreviewWindow] = []

    init?(url: URL, preset: DevicePreset, library: Library, orientation: CustomViewport.Orientation = .portrait) {
        self.preset = preset
        self.library = library
        self.orientation = orientation

        let (width, height) = Self.effectiveSize(for: preset, orientation: orientation)

        // Use the same space as the key window for profile consistency.
        guard let space = library.regularSpaces.first else { return nil }

        let options = PageOptions(
            profile: library.profile(for: space),
            url: url
        )

        let placeholder = PlaceholderDelegate()
        page = library.engine.makePage(options: options, delegate: placeholder)

        super.init()
        page.delegate = self

        show(width: width, height: height)
        Self.active.append(self)
    }

    private final class PlaceholderDelegate: EnginePageDelegate {}

    /// The effective viewport size after applying orientation.
    static func effectiveSize(for preset: DevicePreset, orientation: CustomViewport.Orientation) -> (Int, Int) {
        switch orientation {
        case .portrait:
            return (min(preset.width, preset.height), max(preset.width, preset.height))
        case .landscape:
            return (max(preset.width, preset.height), min(preset.width, preset.height))
        }
    }

    private func show(width: Int, height: Int) {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let w = min(CGFloat(width), visible.width - 40)
        let h = min(CGFloat(height), visible.height - 40)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingMode = .disallowed
        window.title = "\(preset.name) — \(width)×\(height)"
        let dprStr = String(format: "%.1f", preset.dpr)
        window.subtitle = "\(dprStr)× DPR · \(orientation.rawValue)"

        // Wrap the page view in PageHost inside an NSHostingView — same pattern
        // as LittleWindow. This ensures the web view lays out and renders correctly.
        let hostView = ResponsivePreviewContentView(preview: self)
        let hosting = NSHostingView(rootView: hostView)
        window.contentView = hosting

        let anchor = NSApp.keyWindow?.frame ?? visible
        var origin = NSPoint(x: anchor.midX - w / 2 + 30, y: anchor.midY - h / 2)
        origin.x = min(max(origin.x, visible.minX + 20), visible.maxX - w - 20)
        origin.y = min(max(origin.y, visible.minY + 20), visible.maxY - h - 20)
        window.setFrameOrigin(origin)

        self.window = window
        // Match LittleWindow's presentation order: activate the app first,
        // then order the window front. Making a window key before the app is
        // active can leave it invisible.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Rotate between portrait and landscape.
    func toggleOrientation() {
        orientation = orientation == .portrait ? .landscape : .portrait
        let (w, h) = Self.effectiveSize(for: preset, orientation: orientation)
        guard let window else { return }
        window.setContentSize(NSSize(width: CGFloat(w), height: CGFloat(h)))
        window.title = "\(preset.name) — \(w)×\(h)"
        let dprStr = String(format: "%.1f", preset.dpr)
        window.subtitle = "\(dprStr)× DPR · \(orientation.rawValue)"
    }

    func close() {
        guard !didClose else { return }
        window?.close()
        finish()
    }

    private func finish() {
        guard !didClose else { return }
        didClose = true
        page.close()
        Self.active.removeAll { $0 === self }
    }

    /// Close all active preview windows.
    static func closeAll() {
        for window in active {
            window.close()
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) { finish() }

    // MARK: EnginePageDelegate

    func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
        return .allow
    }

    func pageDidRequestClose(_ page: any EnginePage) { close() }

    func page(_ page: any EnginePage, show dialog: EngineDialog) async -> EngineDialogResponse {
        guard let window else { return .cancel }
        let alert = NSAlert()
        switch dialog {
        case .alert(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
        case .confirm(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
        case .prompt(let host, let message, let defaultText):
            alert.messageText = host
            alert.informativeText = message
            let field = NSTextField(string: defaultText)
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            let answer = await alert.beginSheetModal(for: window)
            guard answer == .alertFirstButtonReturn else { return .cancel }
            return .text(field.stringValue)
        case .credentials:
            return .cancel
        }
        let answer = await alert.beginSheetModal(for: window)
        return answer == .alertFirstButtonReturn ? .ok : .cancel
    }
}

/// The SwiftUI content for a responsive preview window. Wraps the page view
/// in PageHost so the web view lays out and renders correctly.
struct ResponsivePreviewContentView: View {
    let preview: ResponsivePreviewWindow

    var body: some View {
        PageHost(view: preview.page.view, focusesPage: true)
            .overlay(alignment: .top) {
                ProgressLine(
                    isLoading: preview.page.state.isLoading,
                    progress: preview.page.state.progress
                )
            }
    }
}
