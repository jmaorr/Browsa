import SwiftUI
import BrowserCore
import BrowserEngine
import Suggest

/// Notify Me in the right panel: ask about the page beside it, and see everything being watched. A panel rather
/// than a sheet, so the page stays usable while you pick a part of it.
struct NotifyPanel: View {
    @Environment(Browser.self) private var browser
    private let watcher = PageWatcher.shared

    enum Kind: String, CaseIterable, Identifiable {
        case changes, appears, disappears, atMost, atLeast, asked
        var id: String { rawValue }
        var title: String {
            switch self {
            case .changes: String(localized: "Anything changes")
            case .appears: String(localized: "Words appear")
            case .disappears: String(localized: "Words go away")
            case .atMost: String(localized: "Number drops to")
            case .atLeast: String(localized: "Number reaches")
            case .asked: String(localized: "You describe it")
            }
        }
        var symbol: String {
            switch self {
            case .changes: "arrow.triangle.2.circlepath"
            case .appears: "text.badge.plus"
            case .disappears: "text.badge.minus"
            case .atMost: "arrow.down.right"
            case .atLeast: "arrow.up.right"
            case .asked: "sparkles"
            }
        }
    }

    @State private var kind = Kind.changes
    @State private var words = ""
    @State private var part: SiteBoost.Zap?
    @State private var minutes = 60
    @State private var picking = false

    private var tab: BrowserTab? { browser.currentTab }
    private var url: URL? {
        guard let u = tab?.url, u.scheme == "http" || u.scheme == "https" else { return nil }
        return u
    }

    var body: some View {
        if tab?.isPrivate == true, watcher.watches.isEmpty {
            PanelEmptyState(title: String(localized: "Private Window"), symbol: "eye.slash", message: String(localized: "Browsa doesn’t watch pages from private tabs."))
        } else if url == nil, watcher.watches.isEmpty {
            PanelEmptyState(title: String(localized: "Nothing to Watch Yet"), symbol: "bell.badge",
                            message: String(localized: "Open a page and Browsa can tell you when it changes: a price, a sold-out sign, a reply."))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let url, tab?.isPrivate != true { form(url) }
                    if !watcher.watches.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            PanelSectionTitle(String(localized: "Watching"))
                            ForEach(watcher.watches) { WatchRow(watch: $0) }
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: url) { part = nil }
        }
    }

    private func form(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                FaviconView(url: url, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab?.displayTitle ?? URLNormalizer.displayHost(url)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(URLNormalizer.displayHost(url)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                PanelSectionTitle(String(localized: "Tell me when"))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                    ForEach(Kind.allCases.filter { $0 != .asked || (PageWatcher.canAsk && AIFeature.anyOn(in: browser.library)) }) { k in
                        KindTile(kind: k, isOn: kind == k) { withAnimation(Motion.snappy) { kind = k; words = "" } }
                    }
                }
            }
            VStack(spacing: 0) {
                if kind != .changes {
                    TextField(prompt, text: $words, axis: kind == .asked ? .vertical : .horizontal)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .lineLimit(1...3)
                        .onSubmit { if condition != nil { add(url) } }
                        .padding(.horizontal, 12).frame(minHeight: 40)
                    line
                }
                row(String(localized: "Watch")) {
                    if let part {
                        Text(part.label).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                        PanelIconButton(symbol: "xmark", help: String(localized: "Watch the whole page")) { self.part = nil }
                    } else {
                        Button(action: pick) {
                            HStack(spacing: 6) {
                                Text(picking ? String(localized: "Click a part of the page") : needsPart ? String(localized: "Pick the number") : String(localized: "Whole page"))
                                Image(systemName: "scope").font(.system(size: 11, weight: .semibold))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(needsPart || picking ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .disabled(picking)
                        .help("Pick just one part of the page")
                    }
                }
                line
                row(String(localized: "Check")) {
                    Menu {
                        Picker("Check", selection: $minutes) {
                            ForEach(Self.intervals, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } label: {
                        HStack(spacing: 6) {
                            Text(Self.intervals.first { $0.0 == minutes }?.1 ?? "")
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(.rect)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
            }
            .panelCard(cornerRadius: 12)
            VStack(spacing: 8) {
                Button { add(url) } label: { Text("Notify Me").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                    .disabled(condition == nil || needsPart)
                Text("Checks while Browsa is open. Nothing leaves this Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private static let intervals = [(15, String(localized: "Every 15 minutes")), (60, String(localized: "Every hour")), (1440, String(localized: "Every day"))]

    private var line: some View { Divider().opacity(0.5).padding(.leading, 12) }

    /// A label at the left and its value at the right, across the whole card.
    private func row(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 12)
            value()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private var needsPart: Bool { (kind == .atMost || kind == .atLeast) && part == nil }

    private var prompt: String {
        switch kind {
        case .appears: String(localized: "In stock")
        case .disappears: String(localized: "Sold out")
        case .atMost, .atLeast: "50"
        case .asked: String(localized: "Tickets for Friday are on sale")
        case .changes: ""
        }
    }

    private var condition: PageWatch.Condition? {
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .changes: return .changes
        case .appears: return w.isEmpty ? nil : .appears(w)
        case .disappears: return w.isEmpty ? nil : .disappears(w)
        case .atMost: return PageWatch.firstNumber(in: w).map { .atMost($0) }
        case .atLeast: return PageWatch.firstNumber(in: w).map { .atLeast($0) }
        case .asked: return w.isEmpty ? nil : .asked(w)
        }
    }

    private func pick() {
        guard let page = browser.currentController?.page else { return }
        picking = true
        let here = url
        Task {
            let picked = await ZapPicker.choose(on: page)
            picking = false
            if url == here { part = picked }
        }
    }

    private func add(_ url: URL) {
        guard let condition, !needsPart else { return }
        watcher.add(PageWatch(url: url, title: tab?.displayTitle ?? URLNormalizer.displayHost(url), spaceID: browser.currentSpace.id,
                              selector: part?.selector, partName: part?.label, condition: condition, everyMinutes: minutes))
        words = ""
        part = nil
        kind = .changes
        browser.showToast(String(localized: "Browsa will tell you"))
    }
}

/// One thing to be told about: a symbol over its name, filled when picked.
private struct KindTile: View {
    let kind: NotifyPanel.Kind
    let isOn: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 7) {
                Image(systemName: kind.symbol).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    .frame(height: 16)
                Text(kind.title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).frame(height: 58)
            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.12 : 0.06)), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct WatchRow: View {
    @Environment(Browser.self) private var browser
    let watch: PageWatch
    @State private var hovering = false

    private var watcher: PageWatcher { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            FaviconView(url: watch.url, size: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(watch.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(asks).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text(status).font(.caption).foregroundStyle(watch.problem == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange)).lineLimit(2)
            }
            Spacer(minLength: 4)
            Menu {
                Button("Look Now", systemImage: "arrow.clockwise") { Task { await watcher.check(watch.id) } }
                Button(watch.isOn ? String(localized: "Pause") : String(localized: "Resume"), systemImage: watch.isOn ? "pause" : "play") { watcher.setOn(watch.id, !watch.isOn) }
                Divider()
                Button("Stop Watching", systemImage: "trash", role: .destructive) { withAnimation(Motion.snappy) { watcher.remove(watch.id) } }
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(.rect) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel("Options for \(watch.title)")
        }
        .padding(10)
        .background(.quaternary.opacity(hovering ? 0.8 : 0.4), in: .rect(cornerRadius: 12, style: .continuous))
        .opacity(watch.isOn ? 1 : 0.55)
        .contentShape(.rect)
        .onTapGesture { browser.newTab(url: watch.url) }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(.isButton)
    }

    private var asks: String {
        let what = switch watch.condition {
        case .changes: String(localized: "Anything changes")
        case .appears(let w): String(localized: "“\(w)” appears")
        case .disappears(let w): String(localized: "“\(w)” goes away")
        case .atMost(let n): String(localized: "\(n.formatted()) or lower")
        case .atLeast(let n): String(localized: "\(n.formatted()) or higher")
        case .asked(let q): q
        }
        return watch.partName.map { "\(what) · \($0)" } ?? what
    }

    private var status: String {
        if watcher.checking == watch.id { return String(localized: "Looking…") }
        if !watch.isOn { return String(localized: "Paused") }
        if let p = watch.problem { return p }
        if let d = watch.lastNotified { return String(localized: "Told you \(d.formatted(.relative(presentation: .named)))") }
        guard let d = watch.lastChecked else { return String(localized: "Not looked yet") }
        return String(localized: "Looked \(d.formatted(.relative(presentation: .named)))")
    }
}
