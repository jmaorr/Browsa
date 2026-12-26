import Foundation
import Testing
@testable import BrowserCore

@Suite struct PageFileTests {
    @Test(arguments: ["application/pdf", "image/png", "image/svg+xml", "text/plain", "text/csv", "audio/mpeg", "APPLICATION/PDF"])
    func filesShownOnTheirOwn(type: String) { #expect(PageFile.isFile(mimeType: type)) }

    @Test(arguments: ["text/html", "Text/HTML", "application/xhtml+xml", "text/xml", "multipart/x-mixed-replace",
                      "application/vnd.apple.mpegurl", ""])
    func pagesAndStreams(type: String) { #expect(!PageFile.isFile(mimeType: type)) }

    @Test func anUnknownTypeIsNotAFile() { #expect(!PageFile.isFile(mimeType: nil)) }

    @Test(arguments: [("https://a.com/b.pdf", true), ("HTTP://a.com", true), ("data:text/plain,hi", true),
                      ("mailto:a@b.com", false), ("tel:123", false), ("javascript:void(0)", false)])
    func linksThatCanBeDownloaded(link: String, can: Bool) throws {
        #expect(PageFile.canDownload(try #require(URL(string: link))) == can)
    }

    @Test func onlyErrorsAreProblems() {
        #expect(PageFile.problem(status: 200) == nil)
        #expect(PageFile.problem(status: 206) == nil)
        #expect(PageFile.problem(status: 404) == "The file couldn’t be found.")
        #expect(PageFile.problem(status: 403) == "The site didn’t allow this download.")
        #expect(PageFile.problem(status: 500) == "The site couldn’t send this file.")
    }
}
