import SwiftUI
import BrowserCore

/// What's New: a native page in a tab, about the version it ships in. It shows what's possible, and each part has one
/// button to the place where you set it up. Nothing is changed here. Opened from the announcement card, the Help menu
/// and the command bar, and never by itself.
enum WhatsNew {
    static let url = URL(string: "browsa://whats-new")!
    #if DEBUG
    /// For the test app: moves in a window that isn't in front, and scrolls to a point.
    @MainActor @Observable final class Debug {
        static let shared = Debug()
        var moves = false
        var y: CGFloat?
    }
    #endif
    static func isWhatsNew(_ url: URL?) -> Bool { url?.scheme == "browsa" && url?.host() == "whats-new" }
}

extension Browser {
    /// Opens What's New, or goes to the one already open.
    func openWhatsNew() {
        let space = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        if let existing = space.allTabs.first(where: { lists($0) && WhatsNew.isWhatsNew($0.url) }) {
            select(existing)
        } else {
            openBuiltIn(WhatsNew.url, title: BuiltInPage.title(WhatsNew.url))
        }
    }
}

struct WhatsNewPage: View {
    @Environment(Browser.self) private var browser
    @State private var position = ScrollPosition()

    var body: some View {
        GeometryReader { proxy in
            let isNarrow = proxy.size.width < 720
            ScrollView {
                VStack(spacing: 20) {
                    Text("What’s New in Browsa 1.5")
                        .font(.system(size: isNarrow ? 28 : 38, weight: .bold))
                        .tracking(-0.8)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, isNarrow ? 36 : 56)
                        .padding(.bottom, 12)
                    layouts(isNarrow: isNarrow)
                    pair(isNarrow: isNarrow) { appIcon } _: { themes }
                    plugins(isNarrow: isNarrow)
                    pair(isNarrow: isNarrow) { performance } _: { security }
                    more(isNarrow: isNarrow)
                }
                .frame(maxWidth: 1000)
                .padding(.horizontal, isNarrow ? 16 : 32)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($position)
            #if DEBUG
            .onChange(of: WhatsNew.Debug.shared.y) { _, y in if let y { position.scrollTo(y: y) } }
            #endif
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private func pair(isNarrow: Bool, @ViewBuilder _ first: () -> some View, @ViewBuilder _ second: () -> some View) -> some View {
        let layout = isNarrow ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout { first(); second() }
    }

    // MARK: The big things

    /// The films' own shape, width over height.
    private static let clip: CGFloat = 1.6

    private func layouts(isNarrow: Bool) -> some View {
        WhatsNewCard(title: "New layouts", detail: "Tabs down the side or across the top. The address bar in the sidebar, above the page, or floating over it.",
                     button: "Choose a Layout", artHeight: isNarrow ? 230 : 400) {
            browser.library.openSettings(pane: "appearance")
        } art: { LayoutsArt() }
    }

    private var appIcon: some View {
        WhatsNewCard(title: "Your own app icon", detail: "Eighteen patterns in any colour, or play one and stop it where you like it.",
                     button: "Customise Icon", artShape: Self.clip) {
            AppIconWindow.open()
        } art: { AppIconArt() }
    }

    private var themes: some View {
        WhatsNewCard(title: "Richer Space themes", detail: "Blend up to three colours, and add a little grain.",
                     button: "Edit Spaces", artShape: Self.clip) {
            browser.library.openSettings(pane: "spaces")
        } art: { ClipArt(name: "space-themes") }
    }

    private func plugins(isNarrow: Bool) -> some View {
        WhatsNewCard(title: "New plugins", detail: "Scratchpad is a page to write on beside what you’re reading. Smart Folders name themselves, on this Mac only.",
                     button: "Open Library", artShape: isNarrow ? Self.clip : 1.87) {
            browser.openLibrary()
        } art: { ClipArt(name: "plugins") }
    }

    private var performance: some View {
        WhatsNewCard(title: "Lighter with lots of tabs", detail: "Tabs you haven’t looked at for an hour give their memory back, and reload when you return.",
                     button: "Tab Settings", artShape: Self.clip) {
            browser.library.openSettings(pane: "tabs")
        } art: { ClipArt(name: "tabs-at-rest") }
    }

    private var security: some View {
        WhatsNewCard(title: "Tighter security", detail: "Browsa asks before opening a site with no encryption, and new extensions see a site only when you click them there. Its own WebKit has dozens of Apple’s latest security fixes.",
                     button: "Privacy Settings", artShape: Self.clip) {
            browser.library.openSettings(pane: "privacy")
        } art: { ClipArt(name: "security") }
    }

    // MARK: The rest

    private static let rest: [LocalizedStringKey] = [
        "Pick several tabs with ⌘ or ⇧ and act on them together",
        "Folders among Today’s tabs, with a colour and an icon",
        "Tidy Tabs sorts loose tabs into folders by site",
        "Name and colour a Split View",
        "Send links from other apps to the right Space",
        "Open email links in the app or website you use",
        "Capture any one element of a page",
        "Save a page as a PDF",
        "Mute a site, or clear its data, from the site menu",
        "Reopen a closed window with its tabs",
    ]

    private func more(isNarrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Also in 1.5").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32, alignment: .topLeading), count: isNarrow ? 1 : 2),
                      alignment: .leading, spacing: 12) {
                ForEach(Self.rest.indices, id: \.self) { i in
                    Text(Self.rest[i]).font(.system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, 28)
    }
}

/// One thing that's new: it moving, what it is, and the way to it.
private struct WhatsNewCard<Art: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let button: LocalizedStringKey
    var artHeight: CGFloat = 270
    /// Width over height, for art that has a shape of its own. It's used in place of the height.
    var artShape: CGFloat?
    let open: () -> Void
    @ViewBuilder let art: Art

    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Over a clear box, so a picture bigger than the card is cut off and never widens it.
            space
                .overlay(alignment: .topLeading) { art }
                .clipped()
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 24) {
                    words.frame(minWidth: 380, maxWidth: 560, alignment: .leading)
                    Spacer(minLength: 0)
                    action
                }
                VStack(alignment: .leading, spacing: 16) {
                    words
                    Spacer(minLength: 0)
                    action
                }
            }
            .padding(24)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.primary.opacity(0.045), in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }

    @ViewBuilder private var space: some View {
        if let artShape {
            // As tall as the card's width asks for, however much height is on offer.
            Color.clear.aspectRatio(artShape, contentMode: .fit).fixedSize(horizontal: false, vertical: true)
        } else {
            Color.clear.frame(height: artHeight)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var action: some View {
        Button(button, action: open)
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
            .fixedSize()
    }
}
