import Foundation

/// Telling a file from a web page, for offering to download it.
public enum PageFile {
    /// Whether an address that answered with `mimeType` is a file shown on its own (a PDF, a picture, a text
    /// file) and not a web page. Live streams never end, so they don't count.
    public static func isFile(mimeType: String?) -> Bool {
        guard let type = mimeType?.lowercased(), !type.isEmpty else { return false }
        let notFiles: Set<String> = ["text/html", "application/xhtml+xml", "application/xml", "text/xml",
                                     "multipart/x-mixed-replace", "application/vnd.apple.mpegurl", "application/x-mpegurl"]
        return !notFiles.contains(type)
    }

    /// Whether a link leads to something that can be downloaded by its address alone.
    public static func canDownload(_ link: URL) -> Bool {
        ["http", "https", "data"].contains(link.scheme?.lowercased())
    }

    /// Why a server's answer isn't the file that was asked for, or nil if it is. Without this, a dead link would
    /// save the site's error page under the file's name.
    public static func problem(status: Int) -> String? {
        switch status {
        case 401, 403: "The site didn’t allow this download."
        case 404, 410: "The file couldn’t be found."
        case 400...: "The site couldn’t send this file."
        default: nil
        }
    }
}
