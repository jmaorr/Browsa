import Foundation

/// What to call the device the app runs on, for wording such as "Your tabs stay on this iPhone".
public enum ThisDevice {
    /// "Mac", "iPhone" or "iPad". Read once from the hardware's model name, so it needs no main actor.
    public static let name: String = {
        #if os(macOS)
        return "Mac"
        #else
        // A simulator reports the Mac's architecture as its machine, and its model here.
        var model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if model.isEmpty {
            var info = utsname()
            uname(&info)
            model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return model.hasPrefix("iPad") ? "iPad" : "iPhone"
        #endif
    }()
}
