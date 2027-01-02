import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// The Developer panel: how the page reads to search engines, what its design is made of, a CSS inspector, its
/// pictures and films, and the page at other sizes.
///
/// Everything comes from JavaScript run in the page's own world, plus native Swift services for checking links
/// and sampling colours. The views are built from the parts in DevKit.swift.
struct DeveloperPanel: View {
    @Environment(Browser.self) var browser
    @State var ui = DeveloperUI()

    var body: some View {
        VStack(spacing: 0) {
            DevTabs(selection: $ui.section).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .panelTitleButtons {
            if canRead, [.seo, .design, .media].contains(ui.section) {
                if ui.isLoading {
                    ProgressView().controlSize(.mini).frame(width: 22, height: 22)
                } else {
                    PanelIconButton(symbol: "arrow.clockwise", help: String(localized: "Read the Page Again"), size: 11) { refresh() }
                }
            }
        }
        .onAppear { refresh() }
        .onChange(of: browser.currentTab?.url) { _, url in
            if url != ui.readURL { ui.clear(); refresh() }
        }
        // Re-read when the page finishes loading: reloads, and sites that change page without a new address.
        .onChange(of: browser.currentTab?.isLoading) { _, loading in
            if loading == false, canRead, ui.readURL != nil { refresh() }
        }
        .onChange(of: ui.section) { _, section in
            // The inspector and the sizes look after themselves.
            if canRead, [.seo, .design, .media].contains(section) { refresh() }
        }
    }

    var canRead: Bool {
        guard let url = browser.currentTab?.url else { return false }
        return url.scheme == "http" || url.scheme == "https"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if !canRead {
            PanelEmptyState(title: String(localized: "No Page to Inspect"), symbol: "hammer",
                            message: String(localized: "Open a web page to see how it’s made."))
        } else if ui.isLoading && ui.readURL == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch ui.section {
            case .seo: page { seoContent }
            case .design: page { designContent }
            case .inspector: ScrollView { InspectorSection(ui: ui) }.scrollIndicators(.never)
            case .media: MediaGallerySection(ui: ui)
            case .responsive: ScrollView { ResponsiveViewerSection(ui: ui) }.scrollIndicators(.never)
            }
        }
    }

    private func page<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if let error = ui.error { DevCheck(text: Text(verbatim: error), isGood: false).padding(8) }
                content()
            }
            .padding(.horizontal, 4).padding(.top, 4).padding(.bottom, 16)
        }
        .scrollIndicators(.never)
    }

    private func seoOpen(_ id: String) -> Binding<Bool> {
        Binding { ui.seoExpanded.contains(id) } set: { if $0 { ui.seoExpanded.insert(id) } else { ui.seoExpanded.remove(id) } }
    }
    private func designOpen(_ id: String) -> Binding<Bool> {
        Binding { ui.designExpanded.contains(id) } set: { if $0 { ui.designExpanded.insert(id) } else { ui.designExpanded.remove(id) } }
    }

    // MARK: - SEO

    @ViewBuilder private var seoContent: some View {
        if let meta = ui.metadata {
            VStack(alignment: .leading, spacing: 14) {
                if hasText(meta.title) || hasText(meta.description) { searchPreview(meta) }
                issueList(meta)
            }
            .padding(.horizontal, 8).padding(.bottom, 10)

            DevSection(title: "Page Details", symbol: "doc.text", isOpen: seoOpen("metadata")) { details(meta) }
            DevSection(title: "Sharing", symbol: "square.and.arrow.up", count: meta.openGraph.count + meta.twitter.count, isOpen: seoOpen("sharing")) { sharing(meta) }
        }
        DevSection(title: "Headings", symbol: "textformat.size", count: ui.headings.count, isOpen: seoOpen("headings")) { headingsView }
        DevSection(title: "Links", symbol: "link", count: ui.linkSummary?.total, isOpen: seoOpen("links")) {
            linksView
            brokenLinksView
        }
        DevSection(title: "Images", symbol: "photo", count: ui.images.count, isOpen: seoOpen("images")) { imagesView }
        DevSection(title: "Languages", symbol: "globe", count: ui.hreflang?.count, isOpen: seoOpen("hreflang")) { hreflangView }
        DevSection(title: "Structured Data", symbol: "curlybraces", count: ui.structuredData.map { $0.jsonld.count + $0.microdataCount }, isOpen: seoOpen("structured")) { structuredDataView }
        if let meta = ui.metadata, !otherTags(meta).isEmpty {
            DevSection(title: "Other Tags", symbol: "tag", count: otherTags(meta).count, isOpen: seoOpen("tags")) { tagRows(otherTags(meta)) }
        }
    }

    /// The page as a search result.
    private func searchPreview(_ meta: SEOMetadata) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DevHeading("In Search")
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if let url = URL(string: meta.pageURL) {
                        Text(verbatim: ([url.host() ?? ""] + url.pathComponents.filter { $0 != "/" }).joined(separator: " › "))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Text(verbatim: hasText(meta.title) ? meta.title : URL(string: meta.pageURL)?.host() ?? "")
                    .font(.system(size: 15, weight: .medium)).lineLimit(2)
                if hasText(meta.description) { Text(verbatim: meta.description ?? "").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panelCard()
        }
    }

    private struct Issue: Identifiable {
        let id: String
        let text: Text
        /// The section that shows it.
        let section: String
    }

    private var headingIssues: [Issue] {
        guard let a = ui.headingAnalysis else { return [] }
        var out: [Issue] = []
        if a.hasDuplicateH1 { out.append(Issue(id: "h1s", text: Text("\(a.h1Count) main headings (H1) instead of one"), section: "headings")) }
        if let skip = a.skippedLevels.first {
            out.append(Issue(id: "skip", text: Text("Headings jump from H\(skip.from) to H\(skip.to)"), section: "headings"))
        }
        return out
    }

    /// What's wrong with the page, each thing once and only here. Everything that's simply absent is one line.
    private func issues(_ meta: SEOMetadata) -> [Issue] {
        var out: [Issue] = []
        func add(_ id: String, _ text: Text, _ section: String) { out.append(Issue(id: id, text: text, section: section)) }
        if meta.robots?.lowercased().contains("noindex") == true { add("noindex", Text("Search engines are told to skip this page"), "metadata") }
        var missing: [String] = []
        if meta.titleLength == 0 { missing.append(String(localized: "title")) }
        if meta.descriptionLength == 0 { missing.append(String(localized: "description")) }
        if ui.headingAnalysis?.hasMissingH1 == true { missing.append(String(localized: "main heading")) }
        if !hasText(meta.language) { missing.append(String(localized: "language")) }
        if !hasText(meta.viewport) { missing.append(String(localized: "phone layout")) }
        if !hasText(meta.canonical) { missing.append(String(localized: "canonical address")) }
        let sharing = missingSharing(meta)
        if sharing.count == Self.sharingTags.count { missing.append(String(localized: "sharing preview")) }
        if !missing.isEmpty { add("missing", Text("Missing \(missing.formatted(.list(type: .and)))"), "metadata") }
        if meta.titleLength > 60 { add("title", Text("Title is long: \(meta.titleLength) characters, 60 fit"), "metadata") }
        else if (1..<15).contains(meta.titleLength) { add("title", Text("Title is short: \(meta.titleLength) characters"), "metadata") }
        if meta.descriptionLength > 160 { add("description", Text("Description is long: \(meta.descriptionLength) characters, 160 fit"), "metadata") }
        else if (1..<70).contains(meta.descriptionLength) { add("description", Text("Description is short: \(meta.descriptionLength) characters"), "metadata") }
        if hasText(meta.canonical), canonicalDiffers(from: meta) { add("canonical", Text("Canonical address is another page"), "metadata") }
        out += headingIssues
        let noAlt = ui.images.filter(\.missingAlt).count
        if noAlt > 0 { add("alt", Text("\(noAlt) images without a description"), "images") }
        if !sharing.isEmpty, sharing.count < Self.sharingTags.count { add("sharing", Text("Sharing preview has no \(sharing.formatted(.list(type: .or)))"), "sharing") }
        if ui.structuredData?.jsonld.contains(where: { !$0.valid }) == true { add("structured", Text("Structured data has a mistake"), "structured") }
        return out
    }

    @ViewBuilder private func issueList(_ meta: SEOMetadata) -> some View {
        let list = issues(meta)
        if list.isEmpty {
            DevCheck(text: Text("Nothing found to fix"), isGood: true)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                DevHeading("To Fix")
                DevList(items: list, first: 5) { _, issue in
                    DevButtonRow { withAnimation(Motion.snappy) { _ = ui.seoExpanded.insert(issue.section) } } label: {
                        issue.text.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private func details(_ meta: SEOMetadata) -> some View {
        DevRows {
            DevRow("Title", meta.title)
            DevRow("Description", meta.description, lines: 6)
            DevRow("Canonical", meta.canonical)
            DevRow("Robots", meta.robots)
            DevRow("Language", meta.language)
            DevRow("Viewport", meta.viewport)
            DevRow("Charset", meta.charset)
            if hasText(meta.baseHref) { DevRow("Base Address", meta.baseHref) }
            if hasText(meta.author) { DevRow("Author", meta.author) }
            if hasText(meta.keywords) { DevRow("Keywords", meta.keywords) }
            if hasText(meta.generator) { DevRow("Made With", meta.generator) }
        }
    }

    private static let sharingTags = ["og:title", "og:description", "og:image", "og:url", "og:type", "twitter:card"]
    private func missingSharing(_ meta: SEOMetadata) -> [String] {
        let have = Set((meta.openGraph + meta.twitter).filter { hasText($0.value) }.map { $0.key.lowercased() })
        return Self.sharingTags.filter { !have.contains($0) }
    }

    @ViewBuilder private func sharing(_ meta: SEOMetadata) -> some View {
        let tag = { (key: String) in (meta.openGraph + meta.twitter).first { $0.key.lowercased() == key && hasText($0.value) }?.value }
        // The picture is only fetched once this section is open.
        if let image = tag("og:image").flatMap({ URL(string: $0, relativeTo: URL(string: meta.pageURL)) }) {
            VStack(alignment: .leading, spacing: 0) {
                AsyncImage(url: image) { $0.resizable().scaledToFill() } placeholder: { Color.primary.opacity(0.05) }
                    .frame(maxWidth: .infinity).aspectRatio(1.91, contentMode: .fit).clipped()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: image.host() == nil ? "" : URL(string: meta.pageURL)?.host() ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(verbatim: tag("og:title") ?? meta.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                }
                .padding(10)
            }
            .panelCard()
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
        }
        tagRows(meta.openGraph + meta.twitter)
    }

    private func otherTags(_ meta: SEOMetadata) -> [MetaTag] {
        meta.article + meta.browser + meta.discovery + meta.verification + meta.httpEquiv + meta.other
    }

    private func tagRows(_ tags: [MetaTag]) -> some View {
        DevList(items: tags, first: 12) { _, tag in DevRow(code: tag.key, tag.value) }
    }

    private func hasText(_ value: String?) -> Bool {
        !(value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private func canonicalDiffers(from meta: SEOMetadata) -> Bool {
        guard hasText(meta.canonical) else { return false }
        return normalizedURL(meta.canonical ?? "") != normalizedURL(meta.pageURL)
    }

    private func normalizedURL(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil

        if let scheme = components.scheme {
            if (scheme == "http" && components.port == 80) ||
                (scheme == "https" && components.port == 443) {
                components.port = nil
            }
        }

        let trackingNames = ["fbclid", "gclid", "mc_cid", "mc_eid"]
        components.queryItems = components.queryItems?.filter { item in
            let name = item.name.lowercased()
            return !name.hasPrefix("utm_") && !trackingNames.contains(name)
        }
        if components.queryItems?.isEmpty == true { components.queryItems = nil }

        var path = components.path
        if path.isEmpty { path = "/" }
        if path.hasSuffix("/index.html") { path.removeLast("index.html".count) }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        components.path = path
        return components.string ?? trimmed
    }

    // MARK: Headings, links, images

    @ViewBuilder private var headingsView: some View {
        if ui.headings.isEmpty {
            DevNote("No headings on this page.")
        } else {
            // Clicking finds a heading by its place among those of its level.
            DevList(items: ui.headings, first: 20) { i, heading in
                DevButtonRow(help: "Show on the Page") {
                    highlightOnPage(selector: "h\(heading.level)", index: ui.headings.prefix(i).filter { $0.level == heading.level }.count)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "H\(heading.level)").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                        Text(verbatim: heading.text).font(.system(size: 12, weight: heading.level == 1 ? .semibold : .regular)).lineLimit(1)
                    }
                    .padding(.leading, CGFloat(heading.level - 1) * 12)
                }
            }
        }
    }

    @ViewBuilder private var linksView: some View {
        if let s = ui.linkSummary {
            DevStats(items: [.init(name: "This Site", value: s.internalCount), .init(name: "Other Sites", value: s.externalCount),
                             .init(name: "Nofollow", value: s.nofollow), .init(name: "No Text", value: s.emptyAnchors, isProblem: true)])
            DevList(items: ui.links) { _, link in
                DevButtonRow(help: "Copy Address") { browser.copyFromDeveloper(link.href) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: link.isInternal ? "arrow.turn.down.right" : "arrow.up.forward").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            if !link.text.isEmpty { Text(verbatim: link.text).font(.system(size: 12)).lineLimit(1) }
                            Text(verbatim: link.href).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var imagesView: some View {
        if ui.images.isEmpty {
            DevNote("No images on this page.")
        } else {
            DevStats(items: [.init(name: "No Description", value: ui.images.filter(\.missingAlt).count, isProblem: true),
                             .init(name: "No Fixed Size", value: ui.images.filter { !$0.hasDimensionAttributes }.count)])
            // The ones that need a description first.
            DevList(items: ui.images.filter(\.missingAlt) + ui.images.filter { !$0.missingAlt }) { _, image in
                DevButtonRow(help: "Copy Address") { browser.copyFromDeveloper(image.src) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: fileName(image.src)).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                            Group {
                                if image.missingAlt { Text("No Description").foregroundStyle(.orange) } else { Text(verbatim: image.alt ?? "").foregroundStyle(.secondary) }
                            }
                            .font(.system(size: 11)).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if image.naturalWidth > 0 {
                            Text(verbatim: "\(image.naturalWidth) × \(image.naturalHeight)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func fileName(_ address: String) -> String {
        if address.hasPrefix("data:") { return String(address.prefix(24)) }
        guard let url = URL(string: address), !url.lastPathComponent.isEmpty, url.lastPathComponent != "/" else { return address }
        return url.lastPathComponent
    }

    // MARK: - Design

    @ViewBuilder private var designContent: some View {
        DevSection(title: "Colours", symbol: "paintpalette", count: shownColors.count, isOpen: designOpen("colors")) { colorsView }
        DevSection(title: "Fonts", symbol: "textformat", count: ui.fonts.count, isOpen: designOpen("typography")) { typographyView }
        DevSection(title: "Font Files", symbol: "arrow.down.doc", count: ui.webfonts?.fontFaces.count, isOpen: designOpen("webfonts")) { webfontsView }
        DevSection(title: "CSS Variables", symbol: "curlybraces", count: ui.tokens.count, isOpen: designOpen("tokens")) { tokensView }
        DevSection(title: "Spacing", symbol: "arrow.left.and.right", isOpen: designOpen("spacing")) { spacingView }
        DevSection(title: "Files", symbol: "folder", count: ui.assets.count, isOpen: designOpen("assets")) { assetsView }
        DevSection(title: "Contrast", symbol: "circle.lefthalf.filled", isOpen: designOpen("contrast")) { contrastView }
        DevSection(title: "Colour Picker", symbol: "eyedropper", isOpen: designOpen("picker")) { ColorPickerSection(ui: ui) }
    }

    /// See-through isn't a colour the page uses.
    private var shownColors: [(color: DesignColor, value: DevColor)] {
        ui.colors.compactMap { c in DevColor.parse(c.hex).flatMap { $0.alpha > 0 ? (c, $0) : nil } }
    }

    @ViewBuilder private var colorsView: some View {
        if shownColors.isEmpty {
            DevNote("No colours found.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 10) {
                ForEach(shownColors, id: \.color.id) { item in
                    Button { browser.copyFromDeveloper(item.value.hex) } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(item.value.color).frame(height: 34)
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 1))
                            Text(verbatim: String(item.value.hex.dropFirst())).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        ForEach(item.value.allFormats, id: \.name) { f in Button { browser.copyFromDeveloper(f.value) } label: { Text(verbatim: f.value) } }
                    }
                    .help(Text("Used \(item.color.count) times. Click to copy, right-click for other formats."))
                    .accessibilityLabel(Text(verbatim: item.value.hex))
                }
            }
        }
    }

    /// Decodes a canvas-rendered data URL into an NSImage for the font preview.
    private func fontPreviewImage(_ dataURL: String?) -> NSImage? {
        guard let dataURL,
              let commaRange = dataURL.range(of: ","),
              let data = Data(base64Encoded: String(dataURL[commaRange.upperBound...])) else {
            return nil
        }
        return NSImage(data: data)
    }

    @ViewBuilder private var typographyView: some View {
        if ui.fonts.isEmpty { DevNote("No fonts found.") }
        ForEach(ui.fonts) { font in
            VStack(alignment: .leading, spacing: 6) {
                if let image = fontPreviewImage(font.preview) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity).frame(height: 52)
                        .panelCard(cornerRadius: 8)
                }
                DevRows {
                    DevRow("Name", font.family)
                    DevRow("Sizes", font.sizes.joined(separator: ", "))
                    DevRow("Weights", font.weights.joined(separator: ", "))
                    if let v = font.lineHeights, !v.isEmpty { DevRow("Line Heights", v.joined(separator: ", ")) }
                    if let v = font.letterSpacings, !v.isEmpty { DevRow("Letter Spacing", v.joined(separator: ", ")) }
                }
            }
        }
    }

    @ViewBuilder private var webfontsView: some View {
        if let faces = ui.webfonts?.fontFaces, !faces.isEmpty {
            DevList(items: faces) { _, font in
                HStack(spacing: 8) {
                    Text(verbatim: font.family).font(.system(size: 12)).lineLimit(1)
                    Text(verbatim: "\(font.weight) \(font.style)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 6)
                    if let loaded = font.loaded { Text(loaded ? "Loaded" : "Not Loaded").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
            }
        } else {
            DevNote("None. The page uses fonts that are on your Mac.")
        }
    }

    @ViewBuilder private var tokensView: some View {
        if ui.tokens.isEmpty {
            DevNote("No CSS variables on this page.")
        } else {
            DevList(items: ui.tokens, first: 14) { _, token in
                DevRow(code: token.name, token.value, lines: 1, swatch: DevColor.parse(token.value)?.color, copies: "var(\(token.name))")
            }
        }
    }

    @ViewBuilder private var spacingView: some View {
        if let s = ui.spacing {
            spacingGroup("Margins", s.margins)
            spacingGroup("Padding", s.paddings)
            spacingGroup("Gaps", s.gaps)
        }
    }

    @ViewBuilder private func spacingGroup(_ title: LocalizedStringKey, _ values: [SpacingValue]) -> some View {
        if !values.isEmpty {
            let most = CGFloat(values.map(\.count).max() ?? 1)
            VStack(alignment: .leading, spacing: 2) {
                DevHeading(title)
                DevList(items: values, first: 6) { _, v in
                    DevButtonRow(help: "Show on the Page") { if let s = v.examples?.first { highlightOnPage(selector: s) } } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: v.value).font(.system(size: 11, design: .monospaced)).lineLimit(1).frame(width: 96, alignment: .leading)
                            // How often, compared with the most used.
                            GeometryReader { g in
                                Capsule().fill(.primary.opacity(0.22)).frame(width: max(3, g.size.width * CGFloat(v.count) / most), height: 4)
                                    .frame(maxHeight: .infinity)
                            }
                            .frame(height: 14)
                            Text(v.count.formatted()).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 30, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var assetsView: some View {
        if ui.assets.isEmpty {
            DevNote("No files found.")
        } else {
            DevList(items: ui.assets, first: 12) { _, asset in
                DevButtonRow(help: "Copy Address") { browser.copyFromDeveloper(asset.url) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: assetSymbol(asset.kind)).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                        Text(verbatim: fileName(asset.url)).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        if let w = asset.width, let h = asset.height, w > 0 {
                            Text(verbatim: "\(w) × \(h)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func assetSymbol(_ kind: String) -> String {
        switch kind {
        case "image": "photo"
        case "icon": "app.dashed"
        case "font": "textformat"
        case "video": "video"
        case "media": "play.rectangle"
        default: "doc"
        }
    }

    // MARK: Contrast

    @ViewBuilder private var contrastView: some View {
        let fg = DevColor.parse(ui.contrastForeground) ?? DevColor(red: 0, green: 0, blue: 0)
        let bg = DevColor.parse(ui.contrastBackground) ?? DevColor(red: 1, green: 1, blue: 1)
        let ratio = fg.contrastRatio(against: bg)

        HStack {
            Text("Reads Like This").font(.system(size: 15, weight: .semibold))
            Spacer()
            Text(verbatim: String(format: "%.1f:1", ratio)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(fg.color)
        .padding(14)
        .background(bg.color, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 1))

        contrastField("Text", color: fg, value: $ui.contrastForeground)
        contrastField("Background", color: bg, value: $ui.contrastBackground)
        VStack(alignment: .leading, spacing: 5) {
            DevCheck(text: Text("Large text (AA, 3:1)"), isGood: ratio >= 3)
            DevCheck(text: Text("Normal text (AA, 4.5:1)"), isGood: ratio >= 4.5)
            DevCheck(text: Text("Strictest (AAA, 7:1)"), isGood: ratio >= 7)
        }
    }

    private func contrastField(_ name: LocalizedStringKey, color: DevColor, value: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Menu {
                ForEach(shownColors.prefix(24), id: \.color.id) { item in
                    Button { value.wrappedValue = item.value.hex } label: {
                        Label { Text(verbatim: item.value.hex) } icon: { Image(nsImage: Self.dot(item.value.nsColor)) }
                    }
                }
            } label: {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.color).frame(width: 24, height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.2), lineWidth: 1))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(shownColors.isEmpty)
            .help("Pick One of the Page’s Colours")
            TextField("", text: value, prompt: Text(verbatim: "#000000"))
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 8).frame(height: 24)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 6, style: .continuous))
                .accessibilityLabel(Text(name))
        }
    }

    private static func dot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            color.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true
        }
    }

    // MARK: Refresh

    func refresh() {
        guard canRead else { return }
        let url = browser.currentTab?.url
        ui.isLoading = true
        ui.error = nil

        Task { @MainActor in
            defer { ui.isLoading = false }
            // Fetch the page fresh inside the task — the controller's page can be
            // recreated between the refresh() call and the task running.
            guard let tab = browser.currentTab else { return }
            let controller = browser.library.controller(for: tab)
            guard let page = controller.page else { return }
            // Wait briefly for the page to finish loading so document.title etc. are populated.
            for _ in 0..<20 {
                if !page.state.isLoading { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            switch ui.section {
            case .seo:
                await refreshSEO(page: page)
            case .design:
                await refreshDesign(page: page)
            case .media:
                await refreshMedia(page: page)
            case .inspector, .responsive:
                break // These sections manage their own data
            }
            ui.readURL = url
        }
    }

    private func refreshSEO(page: any EnginePage) async {
        if let raw = try? await page.evaluate(DeveloperScripts.seoMetadata, inWorld: "page"),
           let data = jsonData(raw) {
            ui.metadata = try? JSONDecoder().decode(SEOMetadata.self, from: data)
        }
        if let raw = try? await page.evaluate(DeveloperScripts.seoHeadings, inWorld: "page"),
           let data = jsonData(raw) {
            ui.headings = (try? JSONDecoder().decode([SEOHeading].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.seoHeadingAnalysis, inWorld: "page"),
           let data = jsonData(raw) {
            ui.headingAnalysis = try? JSONDecoder().decode(SEOHeadingAnalysis.self, from: data)
        }
        if let raw = try? await page.evaluate(DeveloperScripts.seoLinks, inWorld: "page"),
           let data = jsonData(raw),
           let dict = try? JSONDecoder().decode(SEOLinksResponse.self, from: data) {
            ui.linkSummary = dict.summary
            ui.links = dict.links
        }
        if let raw = try? await page.evaluate(DeveloperScripts.seoImages, inWorld: "page"),
           let data = jsonData(raw) {
            ui.images = (try? JSONDecoder().decode([SEOImage].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.seoHreflang, inWorld: "page"),
           let data = jsonData(raw) {
            ui.hreflang = try? JSONDecoder().decode(SEOHreflang.self, from: data)
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.seoStructuredData, inWorld: "page"),
           let data = jsonData(raw) {
            ui.structuredData = try? JSONDecoder().decode(SEOStructuredData.self, from: data)
        }
    }

    private func refreshDesign(page: any EnginePage) async {
        if let raw = try? await page.evaluate(DeveloperScripts.designColors, inWorld: "page"),
           let data = jsonData(raw) {
            ui.colors = (try? JSONDecoder().decode([DesignColor].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperScripts.designTypography, inWorld: "page"),
           let data = jsonData(raw) {
            ui.fonts = (try? JSONDecoder().decode([DesignFont].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperScripts.designAssets, inWorld: "page"),
           let data = jsonData(raw) {
            ui.assets = (try? JSONDecoder().decode([DesignAsset].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.designTokens, inWorld: "page"),
           let data = jsonData(raw) {
            ui.tokens = (try? JSONDecoder().decode([DesignToken].self, from: data)) ?? []
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.designWebfonts, inWorld: "page"),
           let data = jsonData(raw) {
            ui.webfonts = try? JSONDecoder().decode(DesignWebfonts.self, from: data)
        }
        if let raw = try? await page.evaluate(DeveloperExtendedScripts.designSpacing, inWorld: "page"),
           let data = jsonData(raw) {
            ui.spacing = try? JSONDecoder().decode(DesignSpacing.self, from: data)
        }
    }

    private func refreshMedia(page: any EnginePage) async {
        MediaThumbnailCache.shared.retryFailed()
        if let raw = try? await page.evaluate(DeveloperMediaScripts.mediaGallery, inWorld: "page"),
           let data = jsonData(raw) {
            ui.mediaItems = (try? JSONDecoder().decode([MediaItem].self, from: data)) ?? []
        }
    }

    func jsonData(_ raw: Any?) -> Data? {
        guard let raw else { return nil }
        if JSONSerialization.isValidJSONObject(raw) {
            return try? JSONSerialization.data(withJSONObject: raw)
        }
        if let string = raw as? String {
            return string.data(using: .utf8)
        }
        return nil
    }
}

/// The shape of the seoLinks script's return value.
private struct SEOLinksResponse: Decodable {
    let summary: SEOLinkSummary
    let links: [SEOLink]
}

// MARK: - Color from hex (legacy support)

extension Color {
    /// A SwiftUI color from a CSS hex string. Prefer `DevColor.parse()` for new code.
    init?(hex: String) {
        guard let devColor = DevColor.parse(hex) else { return nil }
        self = devColor.color
    }
}
