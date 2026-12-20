import AppKit
import Foundation
import IOKit

/// Built-in PROLED XDR hardware, whose bottom display corners need the macOS 27 treatment.
/// External displays never opt in, even when one is connected to a PROLED Mac.
@MainActor
enum PROLEDDisplay {
    static let hasPROLEDHardware: Bool = {
        if platformHasPROLEDName() { return true }
        // The first PROLED model, also the fallback when the registry name is unavailable.
        if hardwareModel() == "Mac17,11" { return true }
        return NSScreen.screens.contains { isBuiltIn($0) && $0.localizedName.localizedCaseInsensitiveContains("PROLED") }
    }()

    static func supportsBottomCorners(on screen: NSScreen?) -> Bool {
        guard let screen, isBuiltIn(screen) else { return false }
        return hasPROLEDHardware || screen.localizedName.localizedCaseInsensitiveContains("PROLED")
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }

    /// Several IOPlatformDevice entries exist; the product name is on the `product` entry, not
    /// necessarily the first one. `product-name` is CFData on Apple Silicon, not always NSString.
    private static func platformHasPROLEDName() -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPlatformDevice"), &iterator) == KERN_SUCCESS else {
            return false
        }
        defer { if iterator != 0 { IOObjectRelease(iterator) } }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            for key in ["product-name", "product-description"] {
                if registryString(service, key)?.localizedCaseInsensitiveContains("PROLED") == true { return true }
            }
        }
        return false
    }

    private static func registryString(_ service: io_service_t, _ key: String) -> String? {
        guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        if let string = value as? NSString { return string as String }
        guard CFGetTypeID(value) == CFDataGetTypeID() else { return nil }
        let data = unsafeBitCast(value, to: CFData.self) as Data
        return String(data: data, encoding: .utf8)?.replacingOccurrences(of: "\0", with: "")
    }

    private static func hardwareModel() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
