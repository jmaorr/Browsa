import SwiftUI

/// What Easels asks on the welcome page once they're switched on: where to keep them.
struct EaselsQuestion: View {
    let browser: Browser

    var body: some View {
        Text("Keep easels in")
        Spacer(minLength: 4)
        Menu { EaselPlaceMenu(browser: browser) } label: {
            if let place = EaselCloud.shared.folder.map(EaselPlace.of) { Text(verbatim: place.name) } else { Text("This Mac") }
        }
        .fixedSize()
    }
}
