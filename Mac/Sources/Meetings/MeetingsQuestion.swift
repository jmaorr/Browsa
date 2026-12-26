import SwiftUI

extension PluginInfo {
    /// For the welcome page's list. Meetings isn't in the Library's own, as it's part of the sidebar.
    static let meetings = PluginInfo(id: "meetings", title: String(localized: "Meetings"), symbol: "calendar", tint: .red,
                                     blurb: String(localized: "Today’s calls, a reminder just before, and Join"), surfaces: [])
}

/// What Meetings asks on the welcome page once they're switched on: the calendar.
struct MeetingsQuestion: View {
    var body: some View {
        let meetings = Meetings.shared
        if meetings.isAllowed {
            Label("Your calendar is connected", systemImage: "checkmark")
        } else if meetings.wasRefused {
            Text("Allow Browsa in System Settings › Privacy & Security › Calendars.")
        } else {
            Text("It reads your calendar on this Mac.")
            Spacer(minLength: 4)
            Button("Allow Calendar") { Task { await meetings.allow() } }
                .buttonStyle(.glass).buttonBorderShape(.capsule)
        }
    }
}
