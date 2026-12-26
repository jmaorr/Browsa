import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

// MARK: - CSS Inspector Section

/// The CSS Inspector: hover-to-inspect overlay with rich element details.
///
/// When hovering over the page, the inspector shows:
/// - **Color swatches** — text, background, border colors with click-to-copy
/// - **Typeface card** — font family, size, weight, line-height
/// - **Box model** — nested margin/border/padding/content visualization
/// - **Matched CSS rules** — rules from stylesheets that match, with property toggles
/// - **Attributes** — the element's HTML attributes
/// - **DOM navigator** — collapsible tree for walking the document
/// - **Live overrides** — toggle/edit CSS properties with export
struct InspectorSection: View {
    @Environment(Browser.self) private var browser
    @Bindable var ui: DeveloperUI

    /// The active polling task, cancelled before starting a new one to
    /// prevent duplicate loops after tab switches or section changes.
    @State private var pollingTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Hover inspector toggle
            hoverToggle
                .padding(.horizontal, 12)
                .padding(.top, 2)

            if let element = ui.inspectedElement {
                // No inner ScrollView — DeveloperPanel wraps this in one.
                VStack(alignment: .leading, spacing: 16) {
                    // Element identity
                    elementHeader(element)

                    // Color swatches
                    if let colors = element.colors, !colors.isEmpty {
                        colorSwatches(colors)
                    }

                    // Typeface
                    if let font = element.font {
                        typefaceCard(font)
                    }

                    styleContent(element)
                    attributesContent(element)

                    // DOM Navigator
                    domNavigator

                    // Live overrides
                    overridesView
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 16)
            } else {
                DevNote(ui.hoverInspectorActive ? "Point at something on the page. Click it to keep it here."
                                                : "See the colours, type, spacing and CSS of anything you point at on the page.")
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDisappear {
            // Cancel polling and remove the overlay from the page; keep
            // hoverInspectorActive so returning restores the inspector.
            pollingTask?.cancel()
            pollingTask = nil
            if ui.hoverInspectorActive {
                Task { @MainActor in
                    guard let page = browser.currentController?.page else { return }
                    _ = try? await page.evaluate(DeveloperExtendedScripts.removeHoverInspector, inWorld: "page")
                }
                ui.inspectedElement = nil
                ui.pinnedSelector = nil
            }
        }
        .onAppear {
            loadDOMTree()
            // If the inspector was left active (e.g. returning from another tab),
            // restart polling — the loop re-injects the script if needed.
            if ui.hoverInspectorActive {
                startHoverPolling()
            }
        }
    }

    // MARK: Hover Toggle

    private var hoverToggle: some View {
        HStack {
            Text("Inspect on Hover").font(.system(size: 13, weight: .medium))
            Spacer()
            if ui.pinnedSelector != nil {
                Button("Let Go", systemImage: "pin.slash") { unpin() }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                    .help("Go back to what’s under the pointer")
            }
            Toggle("Inspect on Hover", isOn: Binding(get: { ui.hoverInspectorActive }, set: { _ in toggleHoverInspector() }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .frame(height: 28)
    }

    private func toggleHoverInspector() {
        ui.hoverInspectorActive.toggle()
        if !ui.hoverInspectorActive {
            pollingTask?.cancel()
            pollingTask = nil
        }
        Task { @MainActor in
            guard let page = browser.currentController?.page else { return }
            if ui.hoverInspectorActive {
                _ = try? await page.evaluate(DeveloperExtendedScripts.installHoverInspector, inWorld: "page")
                startHoverPolling()
            } else {
                _ = try? await page.evaluate(DeveloperExtendedScripts.removeHoverInspector, inWorld: "page")
                ui.inspectedElement = nil
                ui.pinnedSelector = nil
            }
        }
    }

    /// Polls the page for hover and pinned state while the inspector is active.
    /// Re-fetches the page each iteration so tab switches are handled correctly.
    /// If the page doesn't have the inspector script installed (e.g. after a
    /// reload or tab switch), re-injects it automatically.
    private func startHoverPolling() {
        // Cancel any existing polling loop before starting a new one.
        pollingTask?.cancel()
        pollingTask = Task { @MainActor in
            while ui.hoverInspectorActive && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard ui.hoverInspectorActive else { break }

                // Re-fetch the page each iteration — tab switches change it.
                guard let page = browser.currentController?.page else {
                    ui.inspectedElement = nil
                    continue
                }

                // Health check: is the inspector script still installed?
                // After a reload or tab switch the injected DOM elements may be gone.
                let installed = (try? await page.evaluate(
                    "return window.__browsaDevHoverInstalled === true;",
                    inWorld: "page"
                )) as? Bool ?? false
                if !installed {
                    _ = try? await page.evaluate(DeveloperExtendedScripts.installHoverInspector, inWorld: "page")
                    ui.inspectedElement = nil
                    ui.pinnedSelector = nil
                    continue
                }

                // Check pinned state first — it takes priority over hover.
                if let raw = try? await page.evaluate(DeveloperExtendedScripts.readPinnedState, inWorld: "page"),
                   let data = jsonData(raw),
                   let pinned = try? JSONDecoder().decode(InspectedElement.self, from: data) {
                    if ui.inspectedElement?.selector != pinned.selector || ui.pinnedSelector == nil {
                        ui.inspectedElement = pinned
                        ui.pinnedSelector = pinned.selector
                        await fetchMatchedRules(page: page, selector: pinned.selector)
                    }
                    continue // Skip hover update when pinned.
                }

                // No pin — fall back to hover state.
                if ui.pinnedSelector != nil {
                    ui.pinnedSelector = nil
                }
                if let raw = try? await page.evaluate(DeveloperExtendedScripts.readHoverState, inWorld: "page"),
                   let data = jsonData(raw),
                   let element = try? JSONDecoder().decode(InspectedElement.self, from: data) {
                    if ui.inspectedElement?.selector != element.selector {
                        ui.inspectedElement = element
                        await fetchMatchedRules(page: page, selector: element.selector)
                    }
                } else {
                    // No hover state — clear stale element from a previous tab.
                    if ui.inspectedElement != nil && ui.pinnedSelector == nil {
                        ui.inspectedElement = nil
                    }
                }
            }
        }
    }

    /// Unpins the currently pinned element.
    private func unpin() {
        guard let page = browser.currentController?.page else { return }
        Task { @MainActor in
            _ = try? await page.evaluate(DeveloperExtendedScripts.unpinElement, inWorld: "page")
            ui.pinnedSelector = nil
        }
    }

    private func fetchMatchedRules(page: any EnginePage, selector: String) async {
        guard let raw = try? await page.evaluate(
            DeveloperExtendedScripts.matchedRules(selector: selector),
            inWorld: "page"
        ), let data = jsonData(raw) else {
            ui.matchedRules = []
            return
        }
        ui.matchedRules = (try? JSONDecoder().decode([MatchedRule].self, from: data)) ?? []
    }

    private func loadDOMTree() {
        guard let page = browser.currentController?.page else { return }
        Task { @MainActor in
            guard let raw = try? await page.evaluate(DeveloperExtendedScripts.domTree, inWorld: "page"),
                  let data = jsonData(raw) else { return }
            ui.domTree = try? JSONDecoder().decode(DOMNode.self, from: data)
        }
    }

    // MARK: Element Header

    private func elementHeader(_ element: InspectedElement) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("<\(element.tag)>")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                Text("\(Int(element.rect.width))×\(Int(element.rect.height))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(element.selector, forType: .string)
                    browser.showToast(String(localized: "Copied selector"))
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Copy selector")
            }
            Text(element.selector)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(10)
        .panelCard()
    }

    // MARK: Colours

    private func colorSwatches(_ colors: [String: String]) -> some View {
        // The four sides of a border are one thing, and a colour is shown once with everything it's used for.
        var uses: [String: [String]] = [:]
        for (role, css) in colors.sorted(by: { $0.key < $1.key }) {
            guard let c = DevColor.parse(css), c.alpha > 0 else { continue }
            let name = role.hasPrefix("border") ? String(localized: "Border") : role == "text" || role == "color" ? String(localized: "Text")
                : role.hasPrefix("background") ? String(localized: "Background") : role == "outline" ? String(localized: "Outline")
                : role.lowercased().contains("decoration") ? String(localized: "Underline") : role.capitalized
            if uses[c.hex]?.contains(name) != true { uses[c.hex, default: []].append(name) }
        }
        return VStack(alignment: .leading, spacing: 2) {
            if !uses.isEmpty {
                DevHeading("Colours")
                ForEach(uses.sorted { $0.value.count > $1.value.count }, id: \.key) { hex, names in
                    DevRow(code: hex, names.joined(separator: ", "), swatch: DevColor.parse(hex)?.color, copies: hex)
                }
            }
        }
    }

    // MARK: Typeface Card

    private func typefaceCard(_ font: InspectedFont) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DevHeading("Font")
            DevRow("Name", font.family, lines: 2)
            DevRow("Size", "\(font.size) / \(font.lineHeight)")
            DevRow("Weight", font.weight)
            if font.letterSpacing != "normal" { DevRow("Letter Spacing", font.letterSpacing) }
            DevRow("Align", font.textAlign)
            if font.textTransform != "none" { DevRow("Case", font.textTransform) }
        }
    }

    // MARK: Style Content

    private func styleContent(_ element: InspectedElement) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Box model
            boxModelView(element.box)

            // Layout info
            layoutInfo(element)

            // Matched CSS rules
            matchedRulesView
        }
    }

    // MARK: Attributes Content

    @ViewBuilder private func attributesContent(_ element: InspectedElement) -> some View {
        if let attrs = element.attributes, !attrs.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                DevHeading("Attributes")
                ForEach(attrs.sorted { $0.key < $1.key }, id: \.key) { key, value in DevRow(code: key, value, lines: 3) }
            }
        }
    }

    // MARK: Box Model

    private func boxModelView(_ box: BoxModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DevHeading("Box Model")

            VStack(spacing: 0) {
                boxLayer(label: "margin", values: box.margin, color: .orange.opacity(0.15), labelColor: .orange) {
                    boxLayer(label: "border", values: box.border, color: .yellow.opacity(0.15), labelColor: .yellow.opacity(0.8)) {
                        boxLayer(label: "padding", values: box.padding, color: .green.opacity(0.15), labelColor: .green) {
                            VStack(spacing: 2) {
                                Text("\(Int(box.content[0])) × \(Int(box.content[1]))")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                Text("content")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .padding(8)
                            .background(.blue.opacity(0.15), in: .rect(cornerRadius: 4))
                        }
                    }
                }
            }
            .font(.system(size: 11, design: .monospaced))
        }
    }

    /// "0px" says nothing, and "px" goes without saying.
    private func side(_ v: String) -> String { let n = v.replacingOccurrences(of: "px", with: ""); return n == "0" ? "–" : n }

    private func boxLayer<Content: View>(
        label: String,
        values: [String],
        color: Color,
        labelColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: side(values.first ?? "0"))
                .foregroundStyle(labelColor)
            HStack(spacing: 2) {
                Text(verbatim: side(values.count > 3 ? values[3] : "0"))
                    .foregroundStyle(labelColor)
                    .frame(width: 30)
                content()
                Text(verbatim: side(values.count > 1 ? values[1] : "0"))
                    .foregroundStyle(labelColor)
                    .frame(width: 30)
            }
            Text(verbatim: side(values.count > 2 ? values[2] : "0"))
                .foregroundStyle(labelColor)
        }
        .padding(4)
        .background(color, in: .rect(cornerRadius: 4))
    }

    // MARK: Layout Info

    private func layoutInfo(_ element: InspectedElement) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DevHeading("Layout")
            DevRow(code: "display", element.display)
            DevRow(code: "position", element.position)
            if element.zIndex != "auto" { DevRow(code: "z-index", element.zIndex) }
            if let fd = element.flexDirection, fd != "row" { DevRow(code: "flex-direction", fd) }
            if let cols = element.gridTemplateColumns, cols != "none" { DevRow(code: "grid columns", cols) }
        }
    }

    // MARK: Matched CSS Rules

    private var matchedRulesView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DevHeading("CSS Rules")
                Spacer()
                Text("\(ui.matchedRules.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            if ui.matchedRules.isEmpty {
                Text("No matching rules found.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(ui.matchedRules) { rule in
                    matchedRuleRow(rule)
                }
            }
        }
    }

    private func matchedRuleRow(_ rule: MatchedRule) -> some View {
        let collapsed = ui.collapsedRules.contains(rule.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(Motion.snappy) {
                    if collapsed { ui.collapsedRules.remove(rule.id) }
                    else { ui.collapsedRules.insert(rule.id) }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                    Text(rule.selector)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(rule.source)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if !collapsed {
                VStack(alignment: .leading, spacing: 2) {
                    if let media = rule.media {
                        Text("@media \(media)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    ForEach(Array(rule.properties.sorted(by: { $0.key < $1.key })), id: \.key) { key, value in
                        HStack(spacing: 4) {
                            // Toggle to create an override from this property.
                            Button {
                                togglePropertyOverride(selector: ui.inspectedElement?.selector ?? "", property: key, value: value)
                            } label: {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Override this property")

                            Text(key)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.primary)
                            Text(": \(value);")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.leading, 14)
            }
        }
        .padding(6)
        .panelCard(cornerRadius: 8)
    }

    /// Creates a live override from a matched rule property.
    private func togglePropertyOverride(selector: String, property: String, value: String) {
        guard !selector.isEmpty else { return }
        // If an override already exists for this property, remove it; otherwise add it.
        if let existing = ui.overrides.first(where: { $0.selector == selector && $0.property == property }) {
            removeOverride(existing)
        } else {
            let override = CSSOverride(selector: selector, property: property, value: value)
            ui.overrides.append(override)
            applyOverride(override)
        }
    }

    // MARK: DOM Navigator

    private var domNavigator: some View {
        VStack(alignment: .leading, spacing: 6) {
            DevHeading("Page Structure")

            if let tree = ui.domTree {
                ScrollView {
                    DOMNodeRowView(node: tree, depth: 0, onSelect: { selector in
                        highlightOnPage(selector: selector)
                    })
                }
                .frame(maxHeight: 200)
                .scrollIndicators(.hidden)
            } else {
                Text("Loading DOM tree…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func highlightOnPage(selector: String) {
        guard let page = browser.currentController?.page else { return }
        Task { @MainActor in
            _ = try? await page.evaluate(
                DeveloperExtendedScripts.highlight(selector: selector),
                inWorld: "page"
            )
        }
    }

    // MARK: Live Overrides

    private var overridesView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DevHeading("Your Changes")
                Spacer()
                Button {
                    showingAddOverride = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
                .help("Add override")
            }

            if ui.overrides.isEmpty {
                Text("Try out a change on the page: press + here, or beside a CSS property.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(ui.overrides) { override in
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { override.isEnabled },
                            set: { newValue in
                                if let idx = ui.overrides.firstIndex(where: { $0.id == override.id }) {
                                    ui.overrides[idx].isEnabled = newValue
                                    applyOverride(ui.overrides[idx])
                                }
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Text(override.property)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                        Text(": \(override.value)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            removeOverride(override)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                    }
                    .padding(6)
                    .background(.primary.opacity(0.03), in: .rect(cornerRadius: 6))
                }

                HStack(spacing: 8) {
                    Button("Copy as CSS") { exportOverrides() }
                    Button("Undo All") { clearAllOverrides() }
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
        .sheet(isPresented: $showingAddOverride) {
            addOverrideSheet
        }
    }

    @State private var showingAddOverride = false
    @State private var newProperty = ""
    @State private var newValue = ""

    private var addOverrideSheet: some View {
        VStack(spacing: 16) {
            Text("Add CSS Override")
                .font(.headline)
            TextField("Property (e.g. background-color)", text: $newProperty)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
            TextField("Value (e.g. red)", text: $newValue)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
            HStack {
                Button("Cancel") { showingAddOverride = false }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let element = ui.inspectedElement,
                          !newProperty.isEmpty, !newValue.isEmpty else { return }
                    let override = CSSOverride(
                        selector: element.selector,
                        property: newProperty,
                        value: newValue
                    )
                    ui.overrides.append(override)
                    applyOverride(override)
                    newProperty = ""
                    newValue = ""
                    showingAddOverride = false
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    // MARK: Override Actions

    private func applyOverride(_ override: CSSOverride) {
        guard let page = browser.currentController?.page else { return }
        let value = override.isEnabled ? override.value : nil
        Task { @MainActor in
            _ = try? await page.evaluate(
                DeveloperExtendedScripts.applyOverride(
                    selector: override.selector,
                    property: override.property,
                    value: value
                ),
                inWorld: "page"
            )
        }
    }

    private func removeOverride(_ override: CSSOverride) {
        guard let page = browser.currentController?.page else { return }
        ui.overrides.removeAll { $0.id == override.id }
        Task { @MainActor in
            _ = try? await page.evaluate(
                DeveloperExtendedScripts.applyOverride(
                    selector: override.selector,
                    property: override.property,
                    value: nil
                ),
                inWorld: "page"
            )
        }
    }

    private func clearAllOverrides() {
        guard let page = browser.currentController?.page else { return }
        ui.overrides = []
        Task { @MainActor in
            _ = try? await page.evaluate(DeveloperExtendedScripts.clearOverrides, inWorld: "page")
        }
    }

    private func exportOverrides() {
        let css = ui.overrides
            .filter(\.isEnabled)
            .map { "\($0.selector) { \($0.property): \($0.value) !important; }" }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(css, forType: .string)
        browser.showToast(String(localized: "Copied \(ui.overrides.count) overrides as CSS"))
    }

    // MARK: Helpers

    private func jsonData(_ raw: Any?) -> Data? {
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

// MARK: - DOM Node Row View

/// A single row in the DOM navigator tree. Uses a struct instead of AnyView
/// for proper layout — AnyView recursion caused overlapping items.
struct DOMNodeRowView: View {
    let node: DOMNode
    let depth: Int
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                onSelect(node.selector)
            } label: {
                HStack(spacing: 4) {
                    Text(node.tag)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                    if let id = node.elementID {
                        Text("#\(id)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    ForEach(node.classes, id: \.self) { cls in
                        Text(".\(cls)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    if node.childCount > 0 {
                        Text("(\(node.childCount))")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, CGFloat(depth * 12))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Click to highlight on page")

            if let children = node.children {
                ForEach(children) { child in
                    DOMNodeRowView(node: child, depth: depth + 1, onSelect: onSelect)
                }
            }
        }
    }
}
