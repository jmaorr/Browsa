import Foundation
import CryptoKit

/// The files of one web app: Info.plist, icon and program, signed for this Mac.
struct WebAppBundle: Sendable {
    let name: String
    let start: URL
    let browserID: String

    /// A name that's safe as a file name: no slashes, no leading dot, not endless.
    var fileName: String {
        let cleaned = name.map { "/:\\\0\n\r".contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Web App" : String(cleaned.prefix(60))
    }

    /// The same page and name always give the same ID, so an app that's removed and installed again finds its sign-ins.
    var bundleID: String {
        let digest = SHA256.hash(data: Data("\(start.absoluteString)|\(fileName)".utf8)).prefix(6)
        return browserID + ".webapp." + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The site whose links stay in the app: example.com for www.example.com and app.example.com.
    static func site(of host: String) -> String {
        let host = host.lowercased()
        let parts = host.split(separator: ".").map(String.init)
        // An address on the network, or a plain name like localhost.
        guard parts.count > 2, !host.contains(":"), !parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return host }
        // co.uk, com.au and the like: a two-letter country with a short part before it.
        let isDouble = parts[parts.count - 1].count == 2 && parts[parts.count - 2].count <= 3
        return parts.suffix(isDouble ? 3 : 2).joined(separator: ".")
    }

    var info: [String: Any] {
        [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": fileName,
            "CFBundleDisplayName": fileName,
            "CFBundleExecutable": "BrowsaWebApp",
            "CFBundleIconFile": "AppIcon",
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "26.0",
            "NSHighResolutionCapable": true,
            "NSCameraUsageDescription": "\(fileName) can use the camera, for example for video calls.",
            "NSMicrophoneUsageDescription": "\(fileName) can use the microphone, for example for video calls.",
            "NSAppTransportSecurity": ["NSAllowsArbitraryLoadsInWebContent": true, "NSAllowsLocalNetworking": true],
            "BrowsaWebAppURL": start.absoluteString,
            "BrowsaWebAppSite": Self.site(of: start.host() ?? ""),
            "BrowsaWebAppBrowser": browserID,
        ]
    }

    /// Puts the app in `folder`. It's put together elsewhere first, so a half-made app never shows up there.
    func write(into folder: URL, program: URL, icon: Data?) throws -> URL {
        let files = FileManager.default
        let final = folder.appending(path: fileName + ".app", directoryHint: .isDirectory)
        guard !files.fileExists(atPath: final.path) else { throw WebAppProblem.exists(fileName) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? files.removeItem(at: staging) }
        let draft = staging.appending(path: "Draft", directoryHint: .isDirectory)
        try assemble(at: draft, program: program, icon: icon)
        try files.moveItem(at: draft, to: final)
        return final
    }

    func assemble(at bundle: URL, program: URL, icon: Data?) throws {
        let files = FileManager.default
        let contents = bundle.appending(path: "Contents")
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try files.copyItem(at: program, to: contents.appending(path: "MacOS/BrowsaWebApp"))
        if let icon { try icon.write(to: contents.appending(path: "Resources/AppIcon.icns")) }
        try sign(bundle)
    }

    /// Signed for this Mac only ("ad hoc"): macOS won't start an unsigned program on Apple silicon, and the
    /// copied program's own signature doesn't fit the new app around it.
    private func sign(_ bundle: URL) throws {
        let codesign = Process()
        codesign.executableURL = URL(filePath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", "--identifier", bundleID, bundle.path]
        let output = Pipe()
        codesign.standardError = output
        codesign.standardOutput = FileHandle.nullDevice
        try codesign.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else {
            throw WebAppProblem.signing(String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
