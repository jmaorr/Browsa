import AppKit
import PDFKit
import UniformTypeIdentifiers
import Vision

/// A document that goes along with questions: its name and its text. The file itself is only read, once.
struct ChatDocument: Identifiable, Sendable, Equatable {
    let id = UUID()
    let name: String
    let text: String

    /// What the file picker offers.
    static let types: [UTType] = [.pdf, .text, .rtf, .rtfd, .image]
        + ["docx", "doc", "odt"].compactMap { UTType(filenameExtension: $0) }

    private static let mostBytes = 50_000_000
    private static let mostText = 400_000
    /// Reading a scan takes a second or so a page.
    private static let mostScannedPages = 20

    /// Reads the text out of a file, away from the main thread. Pictures and scanned PDFs are read with the
    /// Mac's own text recognition, so nothing is sent anywhere to do it.
    static func read(_ url: URL) async throws -> ChatDocument {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.lastPathComponent
            let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isDirectoryKey])
            guard (info?.fileSize ?? 0) <= mostBytes else { throw ChatError(String(localized: "“\(name)” is too big. Chat reads files up to 50 MB.")) }
            let type = info?.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
            var text: String
            if type.conforms(to: .pdf) {
                text = try pdf(url, name: name)
            } else if type.conforms(to: .image) {
                guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                else { throw ChatError(String(localized: "Browsa couldn’t open “\(name)”.")) }
                text = try recognize(image, name: name)
            } else if let format = rich[url.pathExtension.lowercased()] {
                guard let s = try? NSAttributedString(url: url, options: [.documentType: format], documentAttributes: nil)
                else { throw ChatError(String(localized: "Browsa couldn’t open “\(name)”.")) }
                text = s.string
            } else if type.conforms(to: .text), info?.isDirectory != true {
                var used = String.Encoding.utf8
                guard let s = (try? String(contentsOf: url, usedEncoding: &used)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
                else { throw ChatError(String(localized: "Browsa couldn’t open “\(name)”.")) }
                text = s
            } else {
                throw ChatError(String(localized: "Chat can’t read “\(name)”. It reads PDF, Word, text and picture files."))
            }
            text = text.replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ChatError(String(localized: "There’s no text in “\(name)”.")) }
            return ChatDocument(name: name, text: String(text.prefix(mostText)))
        }.value
    }

    private static let rich: [String: NSAttributedString.DocumentType] = [
        "docx": .officeOpenXML, "doc": .docFormat, "odt": .openDocument, "rtf": .rtf, "rtfd": .rtfd]

    private static func pdf(_ url: URL, name: String) throws -> String {
        guard let doc = PDFDocument(url: url) else { throw ChatError(String(localized: "Browsa couldn’t open “\(name)”.")) }
        guard !doc.isLocked else { throw ChatError(String(localized: "“\(name)” is locked with a password. Unlock it in Preview first.")) }
        let text = doc.string ?? ""
        // Next to no text for its pages: a scan.
        guard text.filter({ !$0.isWhitespace }).count < doc.pageCount * 15 else { return text }
        var pages: [String] = []
        for i in 0..<min(doc.pageCount, mostScannedPages) {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox), scale = min(3, 2400 / max(box.width, box.height, 1))
            let picture = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            if let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) { pages.append(try recognize(image, name: name)) }
        }
        return pages.joined(separator: "\n\n")
    }

    private static func recognize(_ image: CGImage, name: String) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        let image = onPaper(image) ?? image
        // It sometimes fails the first time, while macOS is still getting the recognition ready.
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
            do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
                throw ChatError(String(localized: "Your Mac couldn’t read the text in “\(name)” just now. Try adding it again."))
            }
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// The picture on white, and small ones enlarged. In a see-through picture, black text is read as black on
    /// black: nothing.
    private static func onPaper(_ image: CGImage) -> CGImage? {
        let long = CGFloat(max(image.width, image.height, 1)), scale = long < 1600 ? min(3, 1600 / long) : 1
        let box = CGRect(x: 0, y: 0, width: Int(CGFloat(image.width) * scale), height: Int(CGFloat(image.height) * scale))
        guard let paper = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        paper.setFillColor(.white)
        paper.fill(box)
        paper.interpolationQuality = .high
        paper.draw(image, in: box)
        return paper.makeImage()
    }
}
