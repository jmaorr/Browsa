import AppKit

@objc(BrowsaAskCommand)
final class ScriptAskCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let question = directParameter as? String ?? ""
        return answer(MainActor.assumeIsolated { Self.ask(question) })
    }

    @MainActor private static func ask(_ question: String) -> String? {
        guard !question.isEmpty else { return "Give a question." }
        guard let browser = scriptLibrary?.activeWindow else { return "Browsa has no window open." }
        guard AIFeature.chat.isOn(in: browser.library) else { return "Chat is switched off in Browsa’s settings." }
        browser.openChat()
        if let tab = browser.currentTab, ChatTab.isChat(tab.url) { ChatSession.session(for: tab).ask(question, in: browser) }
        NSApp.activate()
        return nil
    }
}
