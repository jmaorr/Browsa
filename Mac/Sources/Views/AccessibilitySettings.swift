import BrowserEngine
import SwiftUI

/// Settings › Accessibility: easier to read, less movement, and getting around with the keyboard. What macOS already
/// has a switch for (contrast, VoiceOver, captions) Browsa follows, so those are one click away instead of repeated.
struct AccessibilitySettings: View {
    @Environment(Library.self) private var browser

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section("Reading") {
                Picker("Page zoom", selection: $browser.defaultZoom) {
                    ForEach([0.75, 0.85, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3], id: \.self) {
                        Text($0, format: .percent.precision(.fractionLength(0))).tag($0)
                    }
                }
                Picker("Smallest text", selection: $browser.pageAccessibility.smallestText) {
                    Text("Off").tag(0)
                    Divider()
                    ForEach([9, 10, 11, 12, 14, 16, 18, 20, 24], id: \.self) { Text("\($0) pt").tag($0) }
                }
                Toggle("Underline links", isOn: $browser.pageAccessibility.underlinesLinks)
            }
            Section {
                Toggle("Reduce motion", isOn: $browser.pageAccessibility.reducesMotion)
            } header: {
                Text("Motion")
            } footer: {
                Text("Calms Browsa’s own animations, and stops animations and GIFs on websites. Videos still play.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Keyboard") {
                Toggle("Tab moves through links too", isOn: $browser.pageAccessibility.tabReachesLinks)
                Toggle("Outline the selected item on pages", isOn: $browser.pageAccessibility.outlinesFocus)
            }
            Section {
                LabeledContent("VoiceOver, contrast and captions") {
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } footer: {
                Text("Browsa follows what you choose there.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
