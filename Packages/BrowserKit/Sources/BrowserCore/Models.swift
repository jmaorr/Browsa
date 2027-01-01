import BrowserEngine
import Foundation
import CoreGraphics
import Observation
import Suggest

@MainActor @Observable
public final class BrowserTab: Identifiable {
    public let id: UUID
    public var url: URL?
    public var title: String
    public var isPinned: Bool
    public var lastActive: Date
    /// WKWebView.interactionState (back/forward list + scroll), saved when the web view is evicted.
    public var interactionState: Data?
    public var isPrivate: Bool
    /// Set when the tab was opened from a favourite: it belongs to that favourite's tile and stays
    /// out of the Today list.
    public var favoriteID: UUID?
    /// The Mac window this Today tab belongs to, so each window keeps its own Today list (like Arc).
    /// Pinned and favourite tabs ignore it: every window shares those. Nil, or a window that isn't
    /// open, means any window may take the tab. iOS has one window and ignores it.
    public var windowKey: UUID?
    /// A name you gave the tab (double-click it in the sidebar). Shown instead of the page's title.
    public var customTitle: String?
    /// The tab whose link or popup opened this one, while this session lasts (not saved). Closing this
    /// tab goes back there, if you came straight from it, like Chrome and Firefox.
    public var openerID: UUID?
    /// A link or popup opened this tab from `openerID`, rather than you asking for a new tab there. On iPhone and
    /// iPad, Back on its first page goes to that tab. Not saved.
    public var isOpenedByLink = false
    /// Mac, while pinned tabs are shared across Spaces: the pin this tab stands for in its Space. Every
    /// Space's copy of the pin has the same key (`SharedPins`). Kept on this device only, never synced.
    public var pinKey: UUID?
    /// The folder in Today it's in (`Space.todayFolders`), on this Mac only.
    public var todayFolderID: UUID?

    // Live state mirrored from the web view (not persisted).
    public var estimatedProgress: Double = 0
    public var isLoading = false
    public var canGoBack = false
    public var canGoForward = false
    /// Every resource in the current page arrived over an encrypted connection (Mac live state).
    public var isSecure = false
    /// Monotonic live load identity. Unlike a URL, this changes for a same-address reload, so
    /// cached page images and other per-document state cannot survive into the next document.
    public var loadGeneration = 0
    /// Bottom bar collapsed to a small pill because the page is being scrolled down.
    public var isChromeCompact = false
    /// Set when the last load failed; the page area shows an error page with Retry.
    public var loadError: LoadError?
    /// Whether the current page was requested as the desktop site.
    public var isDesktopSite = false
    /// The page is a file shown on its own (a PDF, a picture), which the page menu offers to download.
    public var isFile = false
    /// The colour WebKit shows beyond the page's edges. Nil until the page says.
    public var pageBackground: CGColor?
    /// A new web view hasn't drawn its page yet, so show the tab's last picture over it.
    public var isAwaitingFirstPaint = false
    /// The page has the camera or microphone on: the tab is in a call. Nil otherwise.
    public var call: TabCall?
    /// The page's video and audio: what the sidebar's play button and picture in picture work with.
    public var media = TabMedia()
    /// The page's zoom (1 = actual size), for the address bar's zoom badge. The engine's own value
    /// can't be observed, so the Mac app keeps this one in step whenever it zooms.
    public var pageZoom: Double = 1

    public init(id: UUID = UUID(), url: URL?, title: String = "", isPinned: Bool = false,
                lastActive: Date = .now, interactionState: Data? = nil, isPrivate: Bool = false) {
        self.id = id
        self.url = url
        self.title = title
        self.isPinned = isPinned
        self.lastActive = lastActive
        self.interactionState = interactionState
        self.isPrivate = isPrivate
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if !title.isEmpty { return title }
        if let url { return URLNormalizer.displayHost(url) }
        return String(localized: "New Tab")
    }
}

/// What a tab in a call is using, for the badge that leads back to it.
public struct TabCall: Equatable, Sendable {
    /// The camera is on.
    public var camera: Bool
    /// The microphone is on (false when it's muted or off).
    public var microphone: Bool

    public init(camera: Bool, microphone: Bool) {
        self.camera = camera
        self.microphone = microphone
    }
}

/// What a tab's video and audio are doing (the Mac mirrors the engine's `PageMedia` here).
public struct TabMedia: Equatable, Sendable {
    /// A video big enough to pop out.
    public var hasVideo = false
    public var isPlaying = false
    /// Something played with sound since the page loaded, so a paused video keeps its play button.
    public var hasPlayed = false
    /// Something is playing with sound.
    public var isAudible = false
    /// A video with sound is playing.
    public var isWatching = false
    public var isPictureInPicture = false

    public init(hasVideo: Bool = false, isPlaying: Bool = false, hasPlayed: Bool = false, isAudible: Bool = false,
                isWatching: Bool = false, isPictureInPicture: Bool = false) {
        self.hasVideo = hasVideo
        self.isPlaying = isPlaying
        self.hasPlayed = hasPlayed
        self.isAudible = isAudible
        self.isWatching = isWatching
        self.isPictureInPicture = isPictureInPicture
    }

    public init(_ page: PageMedia) {
        self.init(hasVideo: page.hasVideo, isPlaying: page.isPlaying, hasPlayed: page.hasPlayed, isAudible: page.isAudible,
                  isWatching: page.isWatching, isPictureInPicture: page.isPictureInPicture)
    }

    /// Worth a play/pause button: something played with sound (playing now or paused since), or a video is out.
    /// Muted autoplay (feeds, backgrounds) doesn't count.
    public var showsControls: Bool { isAudible || hasPlayed || isPictureInPicture }
}

@MainActor @Observable
public final class Space: Identifiable {
    public let id: UUID
    public var name: String
    /// SF Symbol name
    public var symbol: String
    /// Index into the app's space colour palette.
    public var colorIndex: Int
    /// The Mac's space theme, on top of `colorIndex` (the iPhone app keeps to the palette). Nil fields fall
    /// back to the palette colour's defaults.
    /// The colour's hue in degrees, 0...360.
    public var themeHue: Double?
    /// How light or dark the colour sits, 0 (lighter) to 1 (darker), within the window's light or dark range.
    public var themeShade: Double?
    /// How much film grain lies over the colour, 0 (none, as nil) to 1.
    public var themeGrain: Double?
    /// Two or three colours blended into each other, or one off the usual strength. The first is `themeHue`'s;
    /// see `SpaceColors.mix(of:)`.
    public var themeMix: [ThemePoint]?
    /// "light" or "dark" keeps the space's whole window in that appearance. Nil follows Browsa's setting.
    public var appearance: String?
    public var pinned: [BrowserTab]
    /// How the pinned tabs are arranged into folders (Mac). Read it through `pinnedTree`, which
    /// fits it to `pinned`. iOS doesn't show folders and keeps it as it is.
    public var pinnedLayout: [PinnedNode] = []
    public var today: [BrowserTab] { didSet { holdFoldersEmptied(since: oldValue) } }
    /// Folders among Today's tabs (Mac, see `TodayOutline`). What's in one is each tab's `todayFolderID`.
    public var todayFolders: [PinnedFolder] = []
    public var selectedTabID: UUID?
    public var isSidebarOpen: Bool
    /// The Private space, which is never saved. On iOS it's always in the list unless the user hides it
    /// while it's empty; on the Mac it shows only while it has tabs.
    public let isPrivate: Bool
    /// The Mac profile (`BrowserSettings.profiles`) whose cookies and logins the space's pages use.
    /// Nil is the default profile.
    public var profileID: UUID?

    public init(id: UUID = UUID(), name: String, symbol: String = "circle.fill", colorIndex: Int = 0,
                pinned: [BrowserTab] = [], today: [BrowserTab] = [], selectedTabID: UUID? = nil, isSidebarOpen: Bool = true,
                isPrivate: Bool = false) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.colorIndex = colorIndex
        self.pinned = pinned
        self.today = today
        self.selectedTabID = selectedTabID
        self.isSidebarOpen = isSidebarOpen
        self.isPrivate = isPrivate
    }

    public var allTabs: [BrowserTab] { pinned + today }

    /// The pinned layout with every pinned tab in it: tabs pinned since it last changed are at the
    /// top level, next to the tab they were pinned beside.
    public var pinnedTree: [PinnedNode] { PinnedOutline.reconciled(pinnedLayout, tabs: pinned.map(\.id)) }

    /// Today's tabs as the sidebar lists them: without the ones a favourite tile holds.
    public var listedToday: [BrowserTab] { today.filter { $0.favoriteID == nil } }

    public var selectedTab: BrowserTab? {
        allTabs.first { $0.id == selectedTabID }
    }
}

// MARK: - Settings

public struct BrowserSettings: Codable, Equatable, Sendable {
    public var searchEngine: SearchEngine = .google
    /// Send typed text to the search engine for suggestions. Off = local suggestions only.
    public var remoteSuggestions = true
    /// Today tabs untouched for this many hours move to the archive.
    public var archiveAfterHours: Double = 12
    /// Block ads and trackers with the built-in content rule list.
    public var blockContent = true
    /// Where links from other apps open.
    public var externalLinksSpaceID: UUID?
    /// Ask for desktop sites on the inner display (like iPad Safari) and mobile sites when folded.
    public var desktopSitesWhenUnfolded = true
    /// iOS 27.3+: Apple's Adaptive Dark Mode, which repaints light pages dark in Dark Mode (`AdaptiveDarkMode`).
    public var adaptiveDarkMode = true
    /// Per-site "Request Desktop/Mobile Site" choices, keyed by host. true = desktop.
    public var siteDesktopOverrides: [String: Bool] = [:]
    /// iOS: how big each site is shown, keyed by host, where it isn't actual size (`PageZoom`). Per device,
    /// as the right size depends on the screen. The Mac keeps its own in its preferences.
    public var siteZoom: [String: Double] = [:]
    /// iPhone Duo: sites that don't use the usual layout, keyed by host. true = full width, false = side
    /// controls (`SiteLayout`). Per device, like the layout itself.
    public var siteFullWidth: [String: Bool] = [:]
    /// iOS: the Private Space shows only while it has tabs. Off, it's always there, last in the list.
    public var hidesEmptyPrivateSpace = false
    /// Remembered camera/microphone/motion answers, keyed by host then permission.
    public var sitePermissions: [String: [String: Bool]] = [:]
    /// Click "Reject" on cookie banners automatically (DuckDuckGo's autoconsent).
    public var declineCookieBanners = true
    /// Strip tracking parameters (utm_*, fbclid…) from links before they load.
    public var cleanLinks = true
    /// Which filter lists feed the ad/tracker blocker, when `blockContent` is on.
    public var filterGroups: Set<FilterGroup> = Set(FilterGroup.allCases)
    /// Sites where blocking (ads, trackers, cookie banners) is switched off. Hosts.
    public var blockingDisabledHosts: Set<String> = []
    /// Certificates the user chose to trust with "Visit Anyway": "host:port" to the SHA-256 of
    /// the certificate. Only that certificate: a different one on the same site asks again.
    public var certificateExceptions: [String: String] = [:]
    /// Open sites on the local network (private addresses such as 10.x.x.x and 192.168.x.x, .local names;
    /// `LocalNetwork`) even when their certificate
    /// isn't trusted, as routers and Home Assistant often use their own.
    public var allowLocalCertificateErrors = false
    /// Mac: new tabs (⌘T) open just below the current tab instead of at the top of Today.
    public var newTabsBelowCurrent = false
    /// Mac: profiles besides the default one. Each keeps its own cookies and logins, and spaces pick one.
    public var profiles: [SpaceProfile] = []

    public init() {}

    /// True when the user turned blockers off for this host (or a parent domain of it).
    public func blockingDisabled(for host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return blockingDisabledHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public init(from decoder: any Decoder) throws {
        // Decode field by field so settings saved by older builds still load.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        searchEngine = try c.decodeIfPresent(SearchEngine.self, forKey: .searchEngine) ?? .google
        remoteSuggestions = try c.decodeIfPresent(Bool.self, forKey: .remoteSuggestions) ?? true
        archiveAfterHours = try c.decodeIfPresent(Double.self, forKey: .archiveAfterHours) ?? 12
        blockContent = try c.decodeIfPresent(Bool.self, forKey: .blockContent) ?? true
        externalLinksSpaceID = try c.decodeIfPresent(UUID.self, forKey: .externalLinksSpaceID)
        desktopSitesWhenUnfolded = try c.decodeIfPresent(Bool.self, forKey: .desktopSitesWhenUnfolded) ?? true
        adaptiveDarkMode = try c.decodeIfPresent(Bool.self, forKey: .adaptiveDarkMode) ?? true
        siteDesktopOverrides = try c.decodeIfPresent([String: Bool].self, forKey: .siteDesktopOverrides) ?? [:]
        siteZoom = try c.decodeIfPresent([String: Double].self, forKey: .siteZoom) ?? [:]
        siteFullWidth = try c.decodeIfPresent([String: Bool].self, forKey: .siteFullWidth) ?? [:]
        hidesEmptyPrivateSpace = try c.decodeIfPresent(Bool.self, forKey: .hidesEmptyPrivateSpace) ?? false
        sitePermissions = try c.decodeIfPresent([String: [String: Bool]].self, forKey: .sitePermissions) ?? [:]
        declineCookieBanners = try c.decodeIfPresent(Bool.self, forKey: .declineCookieBanners) ?? true
        cleanLinks = try c.decodeIfPresent(Bool.self, forKey: .cleanLinks) ?? true
        filterGroups = try c.decodeIfPresent(Set<FilterGroup>.self, forKey: .filterGroups) ?? Set(FilterGroup.allCases)
        blockingDisabledHosts = try c.decodeIfPresent(Set<String>.self, forKey: .blockingDisabledHosts) ?? []
        certificateExceptions = try c.decodeIfPresent([String: String].self, forKey: .certificateExceptions) ?? [:]
        allowLocalCertificateErrors = try c.decodeIfPresent(Bool.self, forKey: .allowLocalCertificateErrors) ?? false
        newTabsBelowCurrent = try c.decodeIfPresent(Bool.self, forKey: .newTabsBelowCurrent) ?? false
        profiles = try c.decodeIfPresent([SpaceProfile].self, forKey: .profiles) ?? []
    }
}

/// A set of cookies, logins and site storage kept apart from the others. Spaces choose one; spaces
/// that share a profile share logins. The default profile isn't listed and has no id.
public struct SpaceProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// Addresses on the user's own network, as typed: private IPv4 and IPv6 ranges, loopback, and
/// names that only resolve locally. Judged on the address in the URL, never on a DNS answer.
public enum LocalNetwork {
    public static func contains(host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if [".local", ".lan", ".home.arpa", ".internal"].contains(where: { host.hasSuffix($0) }) { return true }
        // A single label ("homeassistant", "router") only resolves on the local network.
        if !host.isEmpty, !host.contains("."), !host.contains(":") { return true }
        if let v4 = ipv4(host) {
            switch (v4[0], v4[1]) {
            case (10, _), (127, _): return true
            case (172, 16...31): return true
            case (192, 168): return true
            case (169, 254): return true
            default: return false
            }
        }
        if host.contains(":") {
            // ::1, fe80::/10 (link-local), fc00::/7 (unique local).
            if host == "::1" { return true }
            let first = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let word = UInt16(first, radix: 16) else { return false }
            return word & 0xffc0 == 0xfe80 || word & 0xfe00 == 0xfc00
        }
        return false
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { Int($0) }.filter { (0...255).contains($0) }
        return numbers.count == 4 ? numbers : nil
    }
}

/// One content blocker. WebKit caps each at 150,000 rules, so the filter lists are split
/// across several, the way AdGuard for iOS does it.
public enum FilterGroup: String, Codable, CaseIterable, Sendable, Identifiable {
    case ads, privacy, annoyances
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ads: String(localized: "Ads")
        case .privacy: String(localized: "Trackers")
        case .annoyances: String(localized: "Annoyances")
        }
    }

    public var detail: String {
        switch self {
        case .ads: String(localized: "AdGuard Base and Mobile Ads filters")
        case .privacy: String(localized: "AdGuard Tracking Protection and Social Media filters")
        case .annoyances: String(localized: "Cookie notices, pop-ups, app banners and widgets")
        }
    }
}

/// Why a page couldn't load, shown in place of the page.
public struct LoadError: Equatable, Sendable {
    public enum Kind: Sendable {
        case offline, notFound, timedOut, insecure, other
        /// Only opens over plain HTTP, and Browsa asks before that (Mac only).
        case unencrypted
    }
    public let url: URL?
    public let kind: Kind
    public let detail: String

    public var title: String {
        switch kind {
        case .offline: String(localized: "You're offline")
        case .notFound: String(localized: "Can't find this site")
        case .timedOut: String(localized: "The site took too long to respond")
        case .insecure: String(localized: "This connection isn't private")
        case .unencrypted: String(localized: "This site isn't encrypted")
        case .other: String(localized: "Couldn't open this page")
        }
    }

    public var symbol: String {
        switch kind {
        case .offline: "wifi.slash"
        case .notFound: "questionmark.app.dashed"
        case .timedOut: "clock.badge.exclamationmark"
        case .insecure: "lock.slash"
        case .unencrypted: "lock.open"
        case .other: "exclamationmark.triangle"
        }
    }

    /// The certificate the site showed, when it failed the system's checks. Set means
    /// the error page can offer "Visit Anyway" for this exact certificate.
    public let certificateFingerprint: String?

    /// Certificate problems get "Go Back" (and "Visit Anyway" when the certificate is known), never "Try Again".
    public var canRetry: Bool { kind != .insecure && kind != .unencrypted }
    public var canVisitAnyway: Bool { kind == .unencrypted || kind == .insecure && certificateFingerprint != nil }

    public init(url: URL?, error: NSError) {
        self.url = url
        // The key is BrowserEngine's `ServerCertificate.errorUserInfoKey`.
        certificateFingerprint = error.userInfo["BrowsaCertificateFingerprint"] as? String
        // The key is BrowserEngine's `HTTPSPolicy.unencryptedErrorKey`.
        if error.userInfo["BrowsaUnencrypted"] as? Bool == true {
            kind = .unencrypted
            detail = String(localized: "Browsa couldn't connect securely to \(url?.host() ?? String(localized: "this site")). If you continue, other people on your network could see or change what you read and type there.")
            return
        }
        switch (error.domain, error.code) {
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorDataNotAllowed), (NSURLErrorDomain, NSURLErrorInternationalRoamingOff):
            kind = .offline
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed),
             (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            kind = .notFound
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            kind = .timedOut
        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed), (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
             (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted), (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid), (NSURLErrorDomain, NSURLErrorClientCertificateRejected),
             (NSURLErrorDomain, NSURLErrorClientCertificateRequired):
            kind = .insecure
        default:
            kind = .other
        }
        detail = error.localizedDescription
    }

    /// Cancellations and "frame load interrupted" (a download took over) aren't failures.
    public static func isIgnorable(_ error: NSError) -> Bool {
        (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code))
    }
}

// MARK: - Saved sites

/// A page put aside to read later, from the page menu's Save. A flat list, newest first, like the
/// saved posts in a social app. No folders.
public struct SavedSite: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var url: URL
    public var title: String
    public var savedAt: Date

    public init(id: UUID = UUID(), url: URL, title: String, savedAt: Date = .now) {
        self.id = id
        self.url = url
        self.title = title
        self.savedAt = savedAt
    }
}

// MARK: - Codable snapshot for persistence

/// The saved form of a tab. Shared by the iOS and Mac apps, so the formats can sync later.
public struct TabRecord: Codable, Sendable {
    public var id: UUID, url: URL?, title: String, isPinned: Bool, lastActive: Date, interactionState: Data?
    /// Missing in state saved before favourites owned their tabs.
    public var favoriteID: UUID? = nil
    /// Missing in state saved before each Mac window had its own Today tabs.
    public var windowKey: UUID? = nil
    /// Missing in state saved before tabs could be renamed.
    public var customTitle: String? = nil
    /// Missing unless pinned tabs are shared across Spaces (see `BrowserTab.pinKey`).
    public var pinKey: UUID? = nil
    /// Missing unless it's in a folder in Today.
    public var todayFolderID: UUID? = nil
}

public struct SpaceRecord: Codable, Sendable {
    public var id: UUID, name: String, symbol: String, colorIndex: Int
    public var pinned: [TabRecord], today: [TabRecord], selectedTabID: UUID?, isSidebarOpen: Bool
    /// Missing in state saved before Mac space themes (see `Space`).
    public var themeHue: Double? = nil
    public var themeShade: Double? = nil
    public var appearance: String? = nil
    /// Missing in state saved before grain.
    public var themeGrain: Double? = nil
    /// Missing in state saved before mixes.
    public var themeMix: [ThemePoint]? = nil
    /// Missing in state saved before Mac profiles.
    public var profileID: UUID? = nil
    /// Missing in state saved before pinned folders, and when the space has none.
    public var pinnedLayout: [PinnedNode]? = nil
    /// Missing when Today has no folders.
    public var todayFolders: [PinnedFolder]? = nil
}

public struct BrowserSnapshot: Codable, Sendable {
    public var spaces: [SpaceRecord]
    public var selectedSpaceID: UUID?
    public var favorites: [Favorite]
    public var archive: [TabRecord]
    public var settings: BrowserSettings?
    /// Missing in state saved before Saved Sites existed.
    public var saved: [SavedSite]?

    public init(spaces: [SpaceRecord], selectedSpaceID: UUID?, favorites: [Favorite], archive: [TabRecord],
                settings: BrowserSettings?, saved: [SavedSite]?) {
        self.spaces = spaces
        self.selectedSpaceID = selectedSpaceID
        self.favorites = favorites
        self.archive = archive
        self.settings = settings
        self.saved = saved
    }
}

extension BrowserTab {
    public var record: TabRecord {
        TabRecord(id: id, url: url, title: title, isPinned: isPinned, lastActive: lastActive,
                  interactionState: interactionState, favoriteID: favoriteID,
                  windowKey: isPinned || favoriteID != nil ? nil : windowKey, customTitle: customTitle,
                  pinKey: isPinned ? pinKey : nil, todayFolderID: isPinned ? nil : todayFolderID)
    }
    public convenience init(_ r: TabRecord) {
        self.init(id: r.id, url: r.url, title: r.title, isPinned: r.isPinned,
                  lastActive: r.lastActive, interactionState: r.interactionState)
        favoriteID = r.favoriteID
        windowKey = r.windowKey
        customTitle = r.customTitle
        pinKey = r.pinKey
        todayFolderID = r.todayFolderID
    }
}

extension Space {
    public var record: SpaceRecord {
        SpaceRecord(id: id, name: name, symbol: symbol, colorIndex: colorIndex,
                    pinned: pinned.map(\.record),
                    today: today.filter { !$0.isPrivate }.map(\.record),
                    selectedTabID: selectedTabID, isSidebarOpen: isSidebarOpen,
                    themeHue: themeHue, themeShade: themeShade,
                    appearance: appearance, themeGrain: themeGrain, themeMix: themeMix, profileID: profileID,
                    pinnedLayout: pinnedLayout.contains { $0.folder != nil } ? pinnedTree : nil,
                    todayFolders: todayFolders.isEmpty ? nil : todayFolders)
    }
    public convenience init(_ r: SpaceRecord) {
        self.init(id: r.id, name: r.name, symbol: r.symbol, colorIndex: r.colorIndex,
                  pinned: r.pinned.map(BrowserTab.init), today: r.today.map(BrowserTab.init),
                  selectedTabID: r.selectedTabID, isSidebarOpen: r.isSidebarOpen)
        themeHue = r.themeHue
        themeShade = r.themeShade
        appearance = r.appearance
        themeGrain = r.themeGrain
        themeMix = r.themeMix
        profileID = r.profileID
        pinnedLayout = r.pinnedLayout ?? []
        todayFolders = r.todayFolders ?? []
    }
}
