import BrowserCore
import SwiftUI

/// The next meeting today, with Join. Before the calendar may be read: a button that asks.
struct NextMeetingLine: View {
    @Environment(Browser.self) private var browser
    private var meetings: Meetings { .shared }

    var body: some View {
        if !meetings.isOn {
            if !meetings.wasRefused {
                Button("Show Your Next Meeting") {
                    browser.library.workbench.setEnabled("meetings", true)
                    Task { await meetings.allow() }
                }
                .controlSize(.small)
            }
        } else if let m = meetings.today.first(where: { $0.end > meetings.now }) {
            HStack(spacing: 8) {
                Capsule().fill(m.color).frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: m.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(verbatim: MeetingCard.when(m, meetings.now)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                if m.call != nil { Button("Join") { meetings.join(m, in: browser) }.buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.small) }
            }
        } else {
            Text("No more meetings today").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
