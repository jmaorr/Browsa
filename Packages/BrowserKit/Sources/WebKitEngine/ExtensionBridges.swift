#if os(macOS)
import AppKit
import WebKit
import AVFoundation
import UserNotifications
import BrowserEngine

/// Chrome APIs WebKit doesn't have, done for real by Browsa: the compat script's stand-ins send
/// native messages to these names, answered in-process.
///
/// - `browsa.notifications`: `chrome.notifications.create/clear` as macOS notifications.
/// - `browsa.sidepanel`: `chrome.sidePanel.open` and `setPanelBehavior` show the extension's page in
///   Browsa's right panel.
/// - `browsa.downloads`: `chrome.downloads.download` saves through the app's Downloads list.
/// - `browsa.tts`: `chrome.tts` reads aloud with the Mac's voices (ExtensionSpeech).
@available(macOS 15.4, *)
@MainActor
enum ExtensionBridges {
    static let notifications = "browsa.notifications"
    static let sidePanel = "browsa.sidepanel"
    static let downloads = "browsa.downloads"
    static let speech = "browsa.tts"
    static let names: Set<String> = [notifications, sidePanel, downloads, speech]
    /// What an extension must have to use one, as in Chrome.
    static let permission = [notifications: "notifications", downloads: "downloads", speech: "tts"]

    static func handle(_ name: String, message: Any, extensionID: String, displayName: String, baseURL: URL? = nil,
                       host: (any EngineExtensionHost)?, reply: @escaping (Any?, (any Error)?) -> Void) {
        let body = message as? [String: Any] ?? [:]
        switch name {
        case notifications: notify(body, extensionID: extensionID, from: displayName, reply: reply)
        case sidePanel: panel(body, extensionID: extensionID, baseURL: baseURL, host: host, reply: reply)
        case downloads: download(body, extensionID: extensionID, host: host, reply: reply)
        case speech: ExtensionSpeech.shared.handle(body, extensionID: extensionID, reply: reply)
        default: reply(nil, error("Unknown bridge \(name)"))
        }
    }

    // MARK: Notifications

    private static var asked = false

    private static func notify(_ body: [String: Any], extensionID: String, from name: String, reply: @escaping (Any?, (any Error)?) -> Void) {
        let id = "\(extensionID)|\(body["id"] as? String ?? UUID().uuidString)"
        let center = UNUserNotificationCenter.current()
        switch body["action"] as? String {
        case "clear":
            center.removeDeliveredNotifications(withIdentifiers: [id])
            center.removePendingNotificationRequests(withIdentifiers: [id])
            reply(true, nil)
        case "create":
            let content = UNMutableNotificationContent()
            content.title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
            content.body = body["message"] as? String ?? ""
            content.subtitle = content.title == name ? "" : name
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            Task { @MainActor in
                if !asked {
                    asked = true
                    _ = try? await center.requestAuthorization(options: [.alert, .sound])
                }
                do {
                    try await center.add(request)
                    reply(true, nil)
                } catch {
                    reply(nil, error)
                }
            }
        default:
            reply(nil, error("Unknown notifications action"))
        }
    }

    // MARK: Side panel

    static func opensPanelOnAction(_ extensionID: String) -> Bool {
        UserDefaults.standard.bool(forKey: "sidePanelOnAction." + extensionID)
    }

    /// Side panel pages extensions set with `chrome.sidePanel.setOptions({ path })`, by extension. One
    /// per extension: Browsa's panel isn't per tab, so the latest wins.
    static var panelPages: [String: URL] = [:]

    private static func panel(_ body: [String: Any], extensionID: String, baseURL: URL?, host: (any EngineExtensionHost)?,
                              reply: @escaping (Any?, (any Error)?) -> Void) {
        switch body["action"] as? String {
        case "options":
            if let path = body["path"] as? String, let baseURL, let url = WebKitExtensions.page(path, in: baseURL) {
                panelPages[extensionID] = url
            }
            reply(true, nil)
        case "contexts":
            reply((host?.openExtensionPanels(extensionID: extensionID) ?? []).map(\.absoluteString), nil)
        case "open":
            let shown = host?.showExtensionPanel(extensionID: extensionID, url: panelPages[extensionID]) ?? false
            shown ? reply(true, nil) : reply(nil, error("This extension has no side panel"))
        case "behavior":
            UserDefaults.standard.set(body["openPanelOnActionClick"] as? Bool ?? false, forKey: "sidePanelOnAction." + extensionID)
            reply(true, nil)
        case "getBehavior":
            reply(["openPanelOnActionClick": opensPanelOnAction(extensionID)], nil)
        default:
            reply(nil, error("Unknown sidePanel action"))
        }
    }

    // MARK: Downloads

    private static var nextDownloadID = 1

    private static func download(_ body: [String: Any], extensionID: String, host: (any EngineExtensionHost)?,
                                 reply: @escaping (Any?, (any Error)?) -> Void) {
        guard let raw = body["url"] as? String, let url = URL(string: raw),
              ["http", "https", "data"].contains(url.scheme?.lowercased() ?? "") else {
            reply(nil, error("downloads.download needs an http(s), data: or blob: URL"))
            return
        }
        // WebKit downloads it like a link (cookies, progress, the Downloads list), from the tab in front.
        // Never through a private window: that would use its cookies on the extension's behalf.
        let window = host?.extensionWindows.first { !$0.isPrivate }
        guard let page = window?.activePage as? WebKitPage, let engine = page.engine else {
            reply(nil, error("Open a regular (not private) tab first: Browsa downloads through the tab in front"))
            return
        }
        nextDownloadID += 1
        let downloadID = nextDownloadID
        let filename = body["filename"] as? String
        page.webView.startDownload(using: URLRequest(url: url)) { download in
            engine.downloads.adopt(download, from: page, filename: filename)
        }
        reply(downloadID, nil)
    }

    static func error(_ text: String) -> NSError {
        NSError(domain: "Browsa.Extensions", code: 3, userInfo: [NSLocalizedDescriptionKey: text])
    }
}

/// `chrome.tts`: one voice for all extensions, as in Chrome, where a new text replaces the one being read
/// unless it asks to wait its turn. An extension can only stop or pause its own reading.
@available(macOS 15.4, *)
@MainActor
final class ExtensionSpeech: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ExtensionSpeech()

    private lazy var synthesizer: AVSpeechSynthesizer = {
        let s = AVSpeechSynthesizer()
        s.delegate = self
        return s
    }()
    private var waiting: [ObjectIdentifier: (extensionID: String, reply: (Any?, (any Error)?) -> Void)] = [:]

    func handle(_ body: [String: Any], extensionID: String, reply: @escaping (Any?, (any Error)?) -> Void) {
        let isMine = waiting.values.contains { $0.extensionID == extensionID }
        switch body["action"] as? String {
        case "voices":
            reply(AVSpeechSynthesisVoice.speechVoices().map { ["name": $0.name, "lang": $0.language] }, nil)
        case "speaking":
            reply(synthesizer.isSpeaking, nil)
        case "stop":
            if isMine { synthesizer.stopSpeaking(at: .immediate) }
            reply(true, nil)
        case "pause":
            if isMine { synthesizer.pauseSpeaking(at: .word) }
            reply(true, nil)
        case "resume":
            if isMine { synthesizer.continueSpeaking() }
            reply(true, nil)
        case "speak":
            // Chrome's own limit on one text.
            guard let text = body["text"] as? String, text.utf16.count <= 32768 else {
                reply(nil, ExtensionBridges.error("The text is too long to read aloud"))
                return
            }
            guard !text.isEmpty else { reply("end", nil); return }
            if body["enqueue"] as? Bool != true, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
            let utterance = AVSpeechUtterance(string: text)
            let name = body["voice"] as? String ?? "", lang = body["lang"] as? String ?? ""
            utterance.voice = (name.isEmpty ? nil : AVSpeechSynthesisVoice.speechVoices().first { $0.name == name })
                ?? (lang.isEmpty ? nil : AVSpeechSynthesisVoice(language: lang))
            // Chrome's 1 is the normal speed; the Mac's normal is AVSpeechUtteranceDefaultSpeechRate.
            if let rate = body["rate"] as? Double {
                utterance.rate = min(max(Float(rate) * AVSpeechUtteranceDefaultSpeechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            }
            if let pitch = body["pitch"] as? Double { utterance.pitchMultiplier = min(max(Float(pitch), 0.5), 2) }
            if let volume = body["volume"] as? Double { utterance.volume = min(max(Float(volume), 0), 1) }
            waiting[ObjectIdentifier(utterance)] = (extensionID, reply)
            synthesizer.speak(utterance)
        default:
            reply(nil, ExtensionBridges.error("Unknown tts action"))
        }
    }

    private func finished(_ id: ObjectIdentifier, _ how: String) { waiting.removeValue(forKey: id)?.reply(how, nil) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id, "end") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id, "interrupted") }
    }
}
#endif
