// Draws every HomeIcon into an asset catalog. Run by tools/make-ios-icons.sh.
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import BrowserCore

let catalog = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let files = FileManager.default

func write(_ json: [String: Any], in folder: URL) throws {
    var json = json
    json["info"] = ["author": "xcode", "version": 1]
    try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appending(path: "Contents.json"))
}

func save(_ image: CGImage, to url: URL) throws {
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
}

struct NoPicture: Error {}

@MainActor func picture(_ design: AppIconDesign, dark: Bool) throws -> CGImage {
    let renderer = ImageRenderer(content: HomeIconPicture(design: design, isDark: dark).frame(width: 1024, height: 1024))
    renderer.isOpaque = true
    guard let image = renderer.cgImage else { throw NoPicture() }
    return image
}

func grey(_ image: CGImage) throws -> CGImage {
    guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { throw NoPicture() }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let grey = context.makeImage() else { throw NoPicture() }
    return grey
}

try MainActor.assumeIsolated {
    // Icons no longer in the list.
    for old in (try? files.contentsOfDirectory(at: catalog, includingPropertiesForKeys: nil)) ?? [] where old.pathExtension == "appiconset" {
        try files.removeItem(at: old)
    }
    try files.createDirectory(at: catalog, withIntermediateDirectories: true)
    try write([:], in: catalog)

    for shape in HomeIcon.shapes {
        // Tinted, iOS puts its own colour over a grey picture, so all of a pattern's colours share graphite's.
        let tinted = try grey(picture(HomeIcon(shape: shape, color: .graphite).design, dark: true))
        for color in AppIconColor.allCases {
            let icon = HomeIcon(shape: shape, color: color)
            let folder = catalog.appending(path: "\(icon.name).appiconset", directoryHint: .isDirectory)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try save(picture(icon.design, dark: false), to: folder.appending(path: "light.png"))
            try save(picture(icon.design, dark: true), to: folder.appending(path: "dark.png"))
            try save(tinted, to: folder.appending(path: "tinted.png"))
            let base: [String: Any] = ["idiom": "universal", "platform": "ios", "size": "1024x1024"]
            func other(_ name: String) -> [String: Any] {
                base.merging(["filename": "\(name).png", "appearances": [["appearance": "luminosity", "value": name]]]) { $1 }
            }
            try write(["images": [base.merging(["filename": "light.png"]) { $1 }, other("dark"), other("tinted")]], in: folder)
        }
    }
}
