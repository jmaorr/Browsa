import AppKit
import SwiftUI
import BrowserCore

// The capture editor: a window that opens with every capture, showing the picture with one row of tools above
// it. Markup is live straight away (drag to circle something). Copy, Save PNG and Save PDF finish the job and
// close the window; Trash throws the capture away; closing the window any other way saves it to Downloads as
// a PNG, so a capture is never lost by accident (`CaptureFate` in BrowserCore is that rule).

// MARK: - Tools

enum CaptureTool: String, CaseIterable, Identifiable {
    // In toolbar order. Ellipse is first and the one a new editor starts with, for circling things.
    case ellipse, arrow, rectangle, line, pen, text, select

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ellipse: "Ellipse"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .line: "Line"
        case .pen: "Pen"
        case .text: "Text"
        case .select: "Select and Move"
        }
    }

    var symbol: String {
        switch self {
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .line: "line.diagonal"
        case .pen: "scribble"
        case .text: "textformat"
        case .select: "cursorarrow"
        }
    }

    /// The key that picks the tool, pressed on its own.
    var key: Character {
        switch self {
        case .ellipse: "o"
        case .arrow: "a"
        case .rectangle: "r"
        case .line: "l"
        case .pen: "p"
        case .text: "t"
        case .select: "v"
        }
    }

    var help: String { "\(title) (\(String(key).uppercased()))" }
}

/// The three line weights. Sizes are in points and are multiplied up to the picture's pixels (`markupUnit`).
enum CaptureStroke: String, CaseIterable, Identifiable {
    case thin, medium, thick

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var lineWidth: CGFloat { [.thin: 2, .medium: 4, .thick: 7][self] ?? 4 }
    var fontSize: CGFloat { [.thin: 14, .medium: 20, .thick: 30][self] ?? 20 }
}

// MARK: - Model

/// One open capture: the picture, its marks, the tool in hand, and what has been done with it.
@MainActor @Observable
final class CaptureEditorModel {
    let image: CGImage
    /// Pixels per point: 2 for a capture from a Retina display.
    let scale: CGFloat
    /// Pixels per point of markup (line widths, text sizes).
    let unit: CGFloat
    /// The page the capture is of, for the downloads list. Nil for a private tab.
    let sourceURL: URL?

    var document = AnnotationDocument()
    var tool = CaptureTool.ellipse
    var color = AnnotationColor.red
    var stroke = CaptureStroke.medium
    var selection: UUID?
    /// A short line in the toolbar when something went wrong ("Couldn't save").
    var message: String?
    private(set) var fate = CaptureFate.untouched

    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private weak var browser: Browser?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored weak var canvas: AnnotationCanvasView?

    init(image: CGImage, scale: CGFloat, sourceURL: URL?, library: Library, browser: Browser?) {
        self.image = image
        self.scale = scale
        self.unit = CaptureGeometry.markupUnit(pixelWidth: image.width, scale: scale)
        self.sourceURL = sourceURL
        self.library = library
        self.browser = browser
    }

    var lineWidth: CGFloat { stroke.lineWidth * unit }
    var fontSize: CGFloat { stroke.fontSize * unit }
    /// The picture's size on screen at 100%.
    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    // MARK: Editing

    func undo() { canvas?.endTextEditing(); document.undo(); dropStaleSelection() }
    func redo() { canvas?.endTextEditing(); document.redo(); dropStaleSelection() }

    func deleteSelection() {
        guard let selection else { return }
        document.remove(selection)
        self.selection = nil
    }

    /// Picks a colour for what's drawn next, and recolours the selected mark if there is one.
    func use(_ color: AnnotationColor) {
        self.color = color
        guard var selected = document.annotation(selection) else { return }
        selected.color = color
        document.replace(selected)
    }

    /// Picks a weight for what's drawn next, and applies it to the selected mark if there is one.
    func use(_ stroke: CaptureStroke) {
        self.stroke = stroke
        guard var selected = document.annotation(selection) else { return }
        selected.lineWidth = lineWidth
        if case .text(let origin, let string, _, _) = selected.shape {
            selected.shape = .text(origin: origin, string: string, fontSize: fontSize,
                                   size: AnnotationRenderer.textSize(string, fontSize: fontSize))
        }
        document.replace(selected)
    }

    private func dropStaleSelection() {
        if document.annotation(selection) == nil { selection = nil }
    }

    // MARK: Ways out

    /// The picture with its marks, to the clipboard. Then the window closes.
    func copy() {
        canvas?.endTextEditing()
        guard let png = AnnotationRenderer.pngData(image, annotations: document.annotations, scale: scale) else {
            message = "Couldn't copy the capture"
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        // Some older apps only paste TIFF. Skipped for very large captures, where it would run to hundreds of megabytes.
        if image.width * image.height < 30_000_000, let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation(using: .lzw, factor: 0) {
            pasteboard.setData(tiff, forType: .tiff)
        }
        browser?.showToast("Copied the capture")
        finish(.exported)
    }

    func savePNG() {
        canvas?.endTextEditing()
        if writePNG() { finish(.exported) } else { message = "Couldn't save the capture" }
    }

    func savePDF() {
        canvas?.endTextEditing()
        guard let library, let pdf = AnnotationRenderer.pdfData(image, annotations: document.annotations, scale: scale),
              library.saveScreenshot(pdf, fileExtension: "pdf", sourceURL: sourceURL, in: browser) else {
            message = "Couldn't save the capture"
            return
        }
        finish(.exported)
    }

    /// The system's share menu, under the Share button. The window stays open, and the capture is still
    /// saved when it closes: sharing may have been called off, and there's no telling.
    func share(from anchor: NSView) {
        canvas?.endTextEditing()
        guard let flat = AnnotationRenderer.flattened(image, annotations: document.annotations) else { return }
        let picker = NSSharingServicePicker(items: [NSImage(cgImage: flat, size: pointSize)])
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    /// Throws the capture away: the window closes and nothing is written.
    func trash() {
        canvas?.cancelTextEditing()
        finish(.trashed)
    }

    /// Done, Esc, ⌘W and the close button: the window closes, which saves the capture (`windowClosing`).
    func close() {
        window?.performClose(nil)
    }

    private func finish(_ fate: CaptureFate) {
        self.fate = fate
        window?.close()
    }

    /// The window is closing, or Browsa is quitting with it open. An untouched capture is saved to Downloads
    /// as a PNG, once: quitting calls this and then the window closes and calls it again.
    func windowClosing() {
        canvas?.endTextEditing()
        if fate.close() == .saveToDownloads { writePNG() }
    }

    @discardableResult
    private func writePNG() -> Bool {
        guard let library, let png = AnnotationRenderer.pngData(image, annotations: document.annotations, scale: scale) else { return false }
        return library.saveScreenshot(png, fileExtension: "png", sourceURL: sourceURL, in: browser)
    }
}

// MARK: - Windows

/// The open capture editors. Each capture gets its own window; several can be open at once.
@MainActor
final class CaptureEditors: NSObject, NSWindowDelegate {
    static let shared = CaptureEditors()

    private var open: [(window: NSWindow, model: CaptureEditorModel)] = []

    /// The toolbar row's height, and the narrowest the window can be with every button showing.
    static let barHeight: CGFloat = 46
    // Wide enough that the export buttons keep their names beside the tools.
    static let minimumSize = CGSize(width: 1060, height: 420)

    func open(_ image: CGImage, scale: CGFloat, sourceURL: URL?, library: Library, browser: Browser?) {
        let model = CaptureEditorModel(image: image, scale: scale, sourceURL: sourceURL, library: library, browser: browser)
        let screen = browser?.nsWindow?.screen ?? NSScreen.main
        let room = screen?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let fit = Self.fit(model.pointSize, into: CGSize(width: room.width * 0.86, height: room.height * 0.86 - Self.barHeight))

        let window = CaptureEditorWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: fit.window.width, height: fit.window.height + Self.barHeight)),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                         backing: .buffered, defer: false)
        window.model = model
        window.title = "Capture"
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumSize
        let content = NSHostingView(rootView: CaptureEditorView(model: model, initialZoom: fit.zoom))
        // The window's size is set here, from the picture; SwiftUI isn't to resize it to suit itself.
        content.sizingOptions = []
        window.contentView = content
        window.setContentSize(CGSize(width: fit.window.width, height: fit.window.height + Self.barHeight))
        window.delegate = self
        model.window = window
        // Over the browser window it came from, each new one a little down and right of the last.
        window.center()
        if let last = open.last?.window { window.setFrameTopLeftPoint(window.cascadeTopLeft(from: CGPoint(x: last.frame.minX, y: last.frame.maxY))) }
        open.append((window, model))
        window.makeKeyAndOrderFront(nil)
    }

    /// How big to show a picture of `size` (points) in `room`: at full size if it fits; shrunk to fit if not;
    /// and a tall one (a full-page capture) only shrunk to fit the width, then scrolled.
    static func fit(_ size: CGSize, into room: CGSize) -> (zoom: CGFloat, window: CGSize) {
        guard size.width > 0, size.height > 0 else { return (1, minimumSize) }
        var zoom = min(1, room.width / size.width)
        let isTall = size.height * zoom > room.height * 2
        if !isTall { zoom = min(zoom, room.height / size.height) }
        return (zoom, CGSize(width: max(minimumSize.width, (size.width * zoom).rounded(.up)),
                             height: max(minimumSize.height - barHeight, min(room.height, (size.height * zoom).rounded(.up)))))
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let i = open.firstIndex(where: { $0.window === window }) else { return }
        open[i].model.windowClosing()
        open.remove(at: i)
    }

    /// Browsa is quitting: every capture still open is saved as closing its window would have saved it.
    func saveOpenCaptures() {
        for entry in open { entry.model.windowClosing() }
    }
}

/// The editor's window. Its keys are handled here, ahead of the menu bar, whose ⌘Z, ⌘C and ⌘W belong to the
/// browser windows.
final class CaptureEditorWindow: NSWindow {
    weak var model: CaptureEditorModel?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let model, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command, key == "w" {
            model.close()
            return true
        }
        // While a text mark is being typed, ⌘Z, ⌘C and the rest are the text field's.
        if firstResponder is NSText { return super.performKeyEquivalent(with: event) }
        switch (flags, key) {
        case (.command, "z"): model.undo()
        case ([.command, .shift], "z"): model.redo()
        case (.command, "c"): model.copy()
        case (.command, "s"): model.savePNG()
        case (.command, "p"), ([.command, .shift], "s"): model.savePDF()
        case (.command, "="), (.command, "+"), ([.command, .shift], "="), ([.command, .shift], "+"): model.canvas?.zoom(by: 1.25)
        case (.command, "-"): model.canvas?.zoom(by: 0.8)
        case (.command, "0"): model.canvas?.zoom(to: 1)
        default:
            if flags == .command, event.keyCode == 51 {   // ⌘⌫
                model.trash()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Plain keys (tool letters, ⌫) when the picture doesn't have the keyboard, after a click in the toolbar say.
    override func keyDown(with event: NSEvent) {
        if let canvas = model?.canvas, canvas.handleKey(event) { return }
        super.keyDown(with: event)
    }

    /// Esc, when nothing in the window wanted it.
    override func cancelOperation(_ sender: Any?) { model?.close() }
}

// MARK: - Views

struct CaptureEditorView: View {
    let model: CaptureEditorModel
    let initialZoom: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            CaptureToolbar(model: model)
                .frame(height: CaptureEditors.barHeight)
            Divider()
            AnnotationCanvasHost(model: model, initialZoom: initialZoom,
                                 document: model.document, selection: model.selection, tool: model.tool)
        }
    }
}

/// The one row of controls: tools, colours and weights on the left; the ways out on the right.
private struct CaptureToolbar: View {
    @Bindable var model: CaptureEditorModel
    @State private var shareAnchor = AnchorBox()

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(CaptureTool.allCases) { tool in
                    Button { model.tool = tool; if tool != .select { model.selection = nil } } label: {
                        Image(systemName: tool.symbol)
                            .frame(width: 26, height: 24)
                            .background(model.tool == tool ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                            .foregroundStyle(model.tool == tool ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(tool.help)
                    .accessibilityLabel(tool.title)
                    .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tools")

            Divider().frame(height: 20)

            HStack(spacing: 5) {
                ForEach(AnnotationColor.palette, id: \.color) { entry in
                    Button { model.use(entry.color) } label: {
                        Circle()
                            .fill(Color(red: entry.color.red, green: entry.color.green, blue: entry.color.blue))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 0.5))
                            .padding(2.5)
                            .overlay(Circle().strokeBorder(.tint, lineWidth: model.color == entry.color ? 2 : 0))
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(entry.name)
                    .accessibilityLabel(entry.name)
                    .accessibilityAddTraits(model.color == entry.color ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Colour")

            Divider().frame(height: 20)

            HStack(spacing: 2) {
                ForEach(CaptureStroke.allCases) { stroke in
                    Button { model.use(stroke) } label: {
                        Capsule()
                            .fill(model.stroke == stroke ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .frame(width: 16, height: max(1.5, stroke.lineWidth * 0.8))
                            .frame(width: 26, height: 24)
                            .background(model.stroke == stroke ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("\(stroke.title) Line")
                    .accessibilityLabel("\(stroke.title) line")
                    .accessibilityAddTraits(model.stroke == stroke ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Line weight")

            Divider().frame(height: 20)

            HStack(spacing: 2) {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 24).contentShape(.rect) }
                    .disabled(!model.document.canUndo)
                    .help("Undo (⌘Z)")
                    .accessibilityLabel("Undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 26, height: 24).contentShape(.rect) }
                    .disabled(!model.document.canRedo)
                    .help("Redo (⇧⌘Z)")
                    .accessibilityLabel("Redo")
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.red).lineLimit(1)
            }

            // The ways out, each one click. Glass buttons, as on Browsa's sheets.
            Group {
                Button { model.trash() } label: { Image(systemName: "trash") }
                    .help("Discard This Capture (⌘⌫)")
                    .accessibilityLabel("Discard capture")
                Button { if let view = shareAnchor.view { model.share(from: view) } } label: { Image(systemName: "square.and.arrow.up") }
                    .background(AnchorView(box: shareAnchor))
                    .help("Share…")
                    .accessibilityLabel("Share")
                Button { model.copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .fixedSize()
                    .help("Copy the Picture and Close (⌘C)")
                Button { model.savePDF() } label: { Label("PDF", systemImage: "doc.richtext") }
                    .fixedSize()
                    .help("Save to Downloads as a PDF and Close (⌘P)")
                    .accessibilityLabel("Save as PDF")
                Button { model.savePNG() } label: { Label("PNG", systemImage: "photo") }
                    .fixedSize()
                    .help("Save to Downloads as a PNG and Close (⌘S)")
                    .accessibilityLabel("Save as PNG")
            }
            .buttonStyle(.glass)
            Button("Done") { model.close() }
                .fixedSize()
                .buttonStyle(.glassProminent)
                .help("Save to Downloads and Close (Esc)")
                .accessibilityLabel("Done")
                .accessibilityHint("Saves the capture to Downloads as a PNG and closes the window")
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }
}

/// Holds on to the AppKit view behind a SwiftUI control, for things AppKit shows next to it (the share menu).
@MainActor private final class AnchorBox {
    weak var view: NSView?
}

private struct AnchorView: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}
