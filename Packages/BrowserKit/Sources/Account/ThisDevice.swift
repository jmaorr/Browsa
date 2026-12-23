import Foundation

/// What to call the device the app runs on, for wording such as "Your tabs stay on this iPhone".
public enum ThisDevice {
    /// "Mac", "iPhone" or "iPad". Read once from the hardware's model name, so it needs no main actor.
    public static let name: String = {
        #if os(macOS)
        return "Mac"
        #else
        return model.hasPrefix("iPad") ? "iPad" : "iPhone"
        #endif
    }()

    #if !os(macOS)
    /// An iPhone Duo, folded or open. Known from the first moment of a launch, before there's a screen to measure.
    public static let isDuo = model == "iPhone19,4"

    /// The hardware's model name, such as "iPhone19,4".
    private static let model: String = {
        // A simulator reports the Mac's architecture as its machine, and its model here.
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
    #endif
}
