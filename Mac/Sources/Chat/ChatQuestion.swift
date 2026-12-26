import SwiftUI

/// What Chat asks on the welcome page once it's switched on: which AI answers.
struct ChatQuestion: View {
    let browser: Browser

    var body: some View {
        Text(AppleChat.problem == nil ? "Uses Apple Intelligence, on this Mac." : "Which AI should it use?")
        Spacer(minLength: 4)
        Button(AppleChat.problem == nil ? "Use Another…" : "Choose…") { browser.library.openSettings(pane: "agents") }
            .buttonStyle(.glass).buttonBorderShape(.capsule)
    }
}
