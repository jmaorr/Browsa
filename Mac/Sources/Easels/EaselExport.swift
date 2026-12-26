import AppKit
import BrowserCore
import SwiftUI

/// Other boards. None of them opens another app's board as it is, so each gets the best it can take: a PDF, a picture,
/// the words as rows, or a diagram as code.
enum EaselExport: String, CaseIterable, Identifiable {
    case miro, figjam, milanote, whimsical, freeform
    var id: String { rawValue }
    var name: String { switch self { case .miro: "Miro"; case .figjam: "FigJam"; case .milanote: "Milanote"; case .whimsical: "Whimsical"; case .freeform: "Freeform" } }
    var site: URL? {
        switch self {
        case .miro: URL(string: "https://miro.com/app/dashboard/")
        case .figjam: URL(string: "https://figjam.new")
        case .milanote: URL(string: "https://app.milanote.com")
        case .whimsical: URL(string: "https://whimsical.com")
        case .freeform: nil
        }
    }
}

extension Easel {
    /// Shapes and notes with lines between them.
    var diagram: BoxDiagram? {
        let links = file.items.filter { $0.kind == .link && $0.from != nil && $0.to != nil }, tied = Set(links.flatMap { [$0.from!, $0.to!] })
        let cards = cards.filter { tied.contains($0.id) }
        guard !links.isEmpty, cards.count <= BoxDiagram.mostBoxes else { return nil }
        let at = Dictionary(uniqueKeysWithValues: cards.enumerated().map { ($1.id, $0) })
        let boxes = cards.map { c in
            let look: BoxDiagram.Look = switch c.shape { case .circle?: .circle; case .diamond?: .diamond; case .hexagon?: .hexagon; case .rounded?: .rounded; default: .box }
            return BoxDiagram.Box(c.text, look)
        }
        let lines = links.compactMap { l in at[l.from!].flatMap { a in at[l.to!].map { BoxDiagram.Line(a, $0, text: l.text, isDashed: l.isDashed == true, hasHead: l.arrows > 0) } } }
        return BoxDiagram(boxes: boxes, lines: lines, isAcross: (bounds.map { $0.width > $0.height * 1.4 }) ?? false)
    }

    /// One card to a row, with the column or section it's in.
    var csv: String? {
        let named = Dictionary(uniqueKeysWithValues: file.items.map { ($0.id, $0) })
        func cell(_ s: String) -> String {
            // A spreadsheet would run what begins like a formula.
            let s = ["=", "+", "-", "@"].contains(s.first.map(String.init) ?? "") ? "'" + s : s
            return "\"" + s.replacing("\"", with: "\"\"") + "\""
        }
        let rows = cards.filter { [.note, .text, .todo, .shape].contains($0.kind) && !$0.text.isEmpty }.map { i in
            let home = i.column.flatMap { named[$0]?.text } ?? section(at: CGPoint(x: i.box.midX, y: i.box.midY)).flatMap { named[$0]?.text } ?? ""
            return cell(i.text) + "," + cell(home)
        }
        return rows.isEmpty ? nil : ([cell(String(localized: "Text")) + "," + cell(String(localized: "Topic"))] + rows).joined(separator: "\r\n")
    }

    func export(to app: EaselExport, browser: Browser) {
        let name = (file.title.isEmpty ? String(localized: "Untitled Easel") : file.title).replacing("/", with: "-").replacing(":", with: "-")
        let failed = String(localized: "Couldn’t save it to Downloads")
        switch app {
        case .freeform:
            guard let image = rendered(), let data = pdf() else { return }
            let entry = NSPasteboardItem(), board = NSPasteboard.general
            entry.setData(data, forType: .pdf)
            if let tiff = image.tiffRepresentation { entry.setData(tiff, forType: .tiff) }
            board.clearContents(); board.writeObjects([entry])
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.freeform") else { browser.showToast(String(localized: "Freeform isn’t on this Mac. The easel is copied")); return }
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
            browser.showToast(String(localized: "Copied. Paste it on a Freeform board with ⌘V"))
            return
        case .whimsical where diagram != nil:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(diagram!.mermaid, forType: .string)
            browser.showToast(String(localized: "The diagram is copied. Paste it on a Whimsical board with ⌘V"))
        case .whimsical, .milanote:
            guard let tiff = rendered()?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]), save(png, "\(name).png") else { browser.showToast(failed); return }
            browser.showToast(String(localized: "Saved to Downloads. Drag the picture onto your \(app.name) board"))
        case .figjam:
            guard let data = pdf(), save(data, "\(name).pdf") else { browser.showToast(failed); return }
            browser.showToast(String(localized: "Saved to Downloads. Drag the PDF onto your FigJam board"))
        case .miro:
            guard let data = pdf(), save(data, "\(name).pdf") else { browser.showToast(failed); return }
            let rows = csv.map { save(Data(("\u{FEFF}" + $0).utf8), "\(name).csv") } ?? false
            browser.showToast(rows ? String(localized: "Saved to Downloads: a PDF, and the words as a CSV for sticky notes") : String(localized: "Saved to Downloads. Drag the PDF onto your Miro board"))
        }
        if let site = app.site { browser.newTab(url: site, in: browser.currentSpace, source: .link) }
    }

    /// Never over something that's there.
    private func save(_ data: Data, _ name: String) -> Bool {
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return false }
        let base = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        for n in 1...200 {
            let to = folder.appending(path: n == 1 ? name : "\(base) \(n).\(type)")
            if FileManager.default.fileExists(atPath: to.path) { continue }
            return (try? data.write(to: to, options: .withoutOverwriting)) != nil
        }
        return false
    }
}
