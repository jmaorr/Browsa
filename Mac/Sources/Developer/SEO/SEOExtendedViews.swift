import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// More of the SEO tab: languages, structured data and the check for broken links.
extension DeveloperPanel {

    // MARK: Languages

    @ViewBuilder
    var hreflangView: some View {
        if let hreflang = ui.hreflang, hreflang.count > 0 {
            if !hreflang.hasXDefault { DevNote("No fallback for other languages (x-default)") }
            DevList(items: hreflang.alternates, first: 12) { _, alt in DevRow(code: alt.hreflang, alt.href, lines: 1) }
        } else {
            DevNote("The page doesn’t say it has other languages (hreflang).")
        }
    }

    // MARK: Structured Data

    @ViewBuilder
    var structuredDataView: some View {
        if let sd = ui.structuredData, !sd.jsonld.isEmpty || sd.microdataCount > 0 {
            DevRows {
                ForEach(sd.jsonld) { block in
                    DevButtonRow(help: "Copy") { browser.copyFromDeveloper(block.raw) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            DevCheck(text: Text(verbatim: block.types.isEmpty ? "JSON-LD \(block.index + 1)" : block.types.joined(separator: ", ")), isGood: block.valid)
                            if let error = block.error { Text(verbatim: error).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 21) }
                        }
                    }
                }
            }
            if sd.microdataCount > 0 { DevStats(items: [.init(name: "Microdata", value: sd.microdataCount)]) }
        } else {
            DevNote("None. Structured data lets search engines show extras such as ratings and prices.")
        }
    }

    // MARK: Broken Links

    @ViewBuilder
    var brokenLinksView: some View {
        let checker = ui.linkChecker
        if checker.isChecking {
            HStack(spacing: 8) {
                ProgressView(value: checker.progress).progressViewStyle(.linear)
                Text(verbatim: "\(checker.checkedCount)/\(checker.totalCount)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                PanelIconButton(symbol: "xmark", help: String(localized: "Stop")) { checker.cancel() }
            }
        } else if ui.showLinkChecker, !checker.results.isEmpty {
            let broken = checker.results.filter(\.isBroken)
            HStack {
                if broken.isEmpty { DevCheck(text: Text("All \(checker.okCount) links work"), isGood: true) }
                else { DevCheck(text: Text("\(broken.count) links don’t work"), isGood: false) }
                Spacer(minLength: 6)
                PanelIconButton(symbol: "arrow.clockwise", help: String(localized: "Check Again")) { checker.check(links: ui.links, on: browser.currentTab?.url?.absoluteString) }
            }
            DevList(items: broken) { _, result in
                DevRow(code: result.status.map(String.init) ?? "–", result.url, lines: 1)
            }
        } else {
            Button("Check for Broken Links") {
                ui.showLinkChecker = true
                checker.check(links: ui.links, on: browser.currentTab?.url?.absoluteString)
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
            .disabled(ui.links.isEmpty)
            .help("Asks every site linked here whether the page exists")
        }
    }

    // MARK: Click-to-highlight helper

    /// Highlights an element on the page matching the given selector.
    func highlightOnPage(selector: String, index: Int = 0) {
        guard let page = browser.currentController?.page else { return }
        Task { @MainActor in
            _ = try? await page.evaluate(
                DeveloperExtendedScripts.highlight(selector: selector, index: index),
                inWorld: "page"
            )
        }
    }
}
