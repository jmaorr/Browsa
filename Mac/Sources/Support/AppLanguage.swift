import SwiftUI
import AppKit

/// The language Browsa's own menus and windows are in. It follows the Mac unless one is chosen in Settings › General.
/// The choice is kept where macOS keeps it, so System Settings › Language & Region shows the same one. macOS reads it
/// as an app starts, so a new choice needs a restart.
@MainActor enum AppLanguage {
    private static let key = "AppleLanguages"

    /// The languages in this build, each in its own words: Deutsch, 日本語.
    static let all: [(code: String, name: String)] = Bundle.main.localizations
        .filter { $0 != "Base" }
        .map { code in
            let locale = Locale(identifier: code)
            let name = locale.localizedString(forIdentifier: code) ?? code
            return (code, name.prefix(1).uppercased(with: locale) + name.dropFirst())
        }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

    /// The language chosen for Browsa, or nil when it follows the Mac.
    static var chosen: String? {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let list = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String], !list.isEmpty else { return nil }
            return match(list)
        }
        set {
            if let newValue { UserDefaults.standard.set([newValue], forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// Whether the choice differs from the language on screen.
    static func needsRestart(for choice: String?) -> Bool {
        let mac = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[key] as? [String] ?? []
        return (choice ?? match(mac)) != Bundle.main.preferredLocalizations.first
    }

    private static func match(_ preferences: [String]) -> String? {
        Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: preferences).first
    }
}

/// Quits and opens the same app again. Quitting goes the usual way, so a call still asks first; if that's cancelled,
/// nothing opens.
@MainActor enum AppRestart {
    static func now() {
        let token = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            // Waits for this one to be gone, or `open` would only bring it forward.
            task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec open \"$2\"", "sh",
                              String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
            try? task.run()
        }
        NSApp.terminate(nil)
        // Only back here when quitting was cancelled.
        NotificationCenter.default.removeObserver(token)
    }
}

/// Settings › General › Language.
struct LanguageRow: View {
    @State private var choice = AppLanguage.chosen ?? ""

    var body: some View {
        Picker("Language", selection: $choice) {
            Text("System").tag("")
            Divider()
            ForEach(AppLanguage.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
        }
        .onChange(of: choice) { AppLanguage.chosen = choice.isEmpty ? nil : choice }
        if AppLanguage.needsRestart(for: choice.isEmpty ? nil : choice) {
            LabeledContent("Changes when Browsa restarts") {
                Button("Restart") { AppRestart.now() }
            }
        }
    }
}
