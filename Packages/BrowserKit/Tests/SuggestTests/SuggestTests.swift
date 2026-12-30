import Foundation
import Testing
@testable import Suggest

private func url(_ s: String) -> URL { URL(string: s)! }

private func engine(history: [HistoryEntry] = [],
                    favorites: [Favorite] = [],
                    tabs: [OpenTabSnapshot] = [],
                    seeds: [SeedSite] = []) -> SuggestEngine {
    let index = InMemoryHistoryIndex(history)
    let favs = favorites, openTabs = tabs
    return SuggestEngine(
        localProviders: [
            FavoritesProvider(favorites: { favs }),
            OpenTabsProvider(tabs: { openTabs }),
            HistoryProvider(index: index),
            SeedProvider(sites: seeds),
        ],
        remote: nil, history: index,
        favorites: { favs }, openTabs: { openTabs })
}

@Suite struct MatcherTests {
    @Test func hostPrefixIgnoresSchemeAndWWW() {
        #expect(Matcher.quality(query: "git", url: url("https://www.github.com/"), title: "GitHub") == .hostPrefix)
        #expect(Matcher.quality(query: "https://git", url: url("https://github.com"), title: "") == .hostPrefix)
    }

    @Test func wordPrefixMatchesTitleWords() {
        #expect(Matcher.quality(query: "swift forum", url: url("https://forums.swift.org"), title: "Swift Forums") == .wordPrefix)
    }

    @Test func noMatch() {
        #expect(Matcher.quality(query: "zzz", url: url("https://github.com"), title: "GitHub") == .none)
    }
}

@Suite struct URLNormalizerTests {
    @Test func navigableInputs() {
        #expect(URLNormalizer.urlIfNavigable("github.com")?.absoluteString == "https://github.com")
        #expect(URLNormalizer.urlIfNavigable("localhost:3000")?.absoluteString == "https://localhost:3000")
        #expect(URLNormalizer.urlIfNavigable("http://example.com/a")?.absoluteString == "http://example.com/a")
    }

    /// A device's one-word name with a port, as Home Assistant's own guide gives it.
    @Test func aNameWithAPortIsAnAddress() {
        #expect(URLNormalizer.urlIfNavigable("homeassistant:8123")?.absoluteString == "https://homeassistant:8123")
        #expect(URLNormalizer.urlIfNavigable("my-nas:5001/photos")?.absoluteString == "https://my-nas:5001/photos")
    }

    /// Too short for a port anyone types, or not a port at all.
    @Test func otherColonsAreSearches() {
        for text in ["postgres:16", "john:3", "re:zero", "nas:99999", "nas:", ":8080", "12:3000", "mailto:joe"] {
            #expect(URLNormalizer.urlIfNavigable(text) == nil, "\(text)")
        }
    }

    /// Only an address typed without a scheme leaves the choice of http or https to Browsa.
    @Test func aTypedSchemeIsKept() throws {
        func url(_ s: String) throws -> URL { try #require(URL(string: s)) }
        #expect(URLNormalizer.openAction(for: "localhost:3000") == .openAddress(try url("https://localhost:3000")))
        #expect(URLNormalizer.openAction(for: "github.com") == .openAddress(try url("https://github.com")))
        #expect(URLNormalizer.openAction(for: "https://localhost:3000") == .open(try url("https://localhost:3000")))
        #expect(URLNormalizer.openAction(for: "http://localhost:3000") == .open(try url("http://localhost:3000")))
        #expect(URLNormalizer.openAction(for: "best pizza near me") == nil)
    }

    @Test func searchInputs() {
        #expect(URLNormalizer.urlIfNavigable("best pizza near me") == nil)
        #expect(URLNormalizer.urlIfNavigable("swiftui") == nil)
        #expect(URLNormalizer.urlIfNavigable("end.") == nil)
    }
}

@Suite struct RankingTests {
    @Test func favouriteBeatsHistoryAndSeed() async {
        let e = engine(
            history: [HistoryEntry(url: url("https://gitlab.com"), title: "GitLab", frecency: 20)],
            favorites: [Favorite(url: url("https://github.com"), title: "GitHub", order: 0)],
            seeds: [SeedSite(d: "git-scm.com", n: "Git", w: 0.9)])
        let r = await e.localResults(for: "git", lastEditWasInsertion: true)
        #expect(r.local.first?.kind == .favorite)
        #expect(r.local.first?.url?.host() == "github.com")
    }

    @Test func historyOvertakesSeedAfterAFewVisits() async {
        let f = Frecency()
        let now = Date()
        var score = 0.0
        for _ in 0..<2 { score = f.adding(.typed, to: score, lastUpdate: now, now: now) }
        let e = engine(
            history: [HistoryEntry(url: url("https://news.example.com"), title: "Example News", frecency: score)],
            seeds: [SeedSite(d: "news.ycombinator.com", n: "Hacker News", w: 1.0)])
        let r = await e.localResults(for: "news", lastEditWasInsertion: true)
        #expect(r.local.first?.kind == .history)
    }

    @Test func duplicatesMergeKeepingBestKind() async {
        let e = engine(
            history: [HistoryEntry(url: url("https://github.com/"), title: "GitHub", frecency: 5)],
            favorites: [Favorite(url: url("https://www.github.com"), title: "GitHub", order: 0)],
            seeds: [SeedSite(d: "github.com", n: "GitHub", w: 1)])
        let r = await e.localResults(for: "git", lastEditWasInsertion: true)
        #expect(r.local.count == 1)
        #expect(r.local.first?.kind == .favorite)
    }

    @Test func primaryRowIsSearchOrOpen() async {
        let e = engine()
        let search = await e.localResults(for: "swift testing", lastEditWasInsertion: true)
        #expect(search.primary?.action == .search("swift testing"))
        let open = await e.localResults(for: "example.com", lastEditWasInsertion: true)
        #expect(open.primary?.action == .openAddress(url("https://example.com")))
        let withScheme = await e.localResults(for: "https://example.com", lastEditWasInsertion: true)
        #expect(withScheme.primary?.action == .open(url("https://example.com")))
    }
}

@Suite struct InlineAutocompleteTests {
    let top = [Suggestion(kind: .history, title: "GitHub", action: .open(URL(string: "https://github.com/apple/swift?tab=readme")!), score: 1)]

    @Test func completesHost() {
        let c = InlineAutocomplete.completion(for: "Git", lastEditWasInsertion: true, top: top)
        #expect(c?.typed == "Git")
        #expect(c?.completion == "hub.com")
        #expect(c?.fullText == "Github.com")
    }

    @Test func completesFirstPathSegmentButNeverQuery() {
        let c = InlineAutocomplete.completion(for: "github.com/a", lastEditWasInsertion: true, top: top)
        #expect(c?.completion == "pple")
        #expect(c?.url.absoluteString == "https://github.com/apple")
    }

    /// A dev server or a device: without its port, or over https, the completed address leads nowhere.
    @Test func completionKeepsThePortAndScheme() {
        func complete(_ typed: String, to address: String) -> InlineCompletion? {
            let visited = Suggestion(kind: .history, title: "Dev", action: .open(URL(string: address)!), score: 1)
            return InlineAutocomplete.completion(for: typed, lastEditWasInsertion: true, top: [visited])
        }
        let dev = complete("loc", to: "http://localhost:3000/")
        #expect(dev?.fullText == "localhost:3000")
        #expect(dev?.url.absoluteString == "http://localhost:3000")
        #expect(complete("192.", to: "http://192.168.1.1/")?.url.absoluteString == "http://192.168.1.1")
    }

    @Test func noCompletionAfterBackspaceOrSpace() {
        #expect(InlineAutocomplete.completion(for: "git", lastEditWasInsertion: false, top: top) == nil)
        #expect(InlineAutocomplete.completion(for: "git hub", lastEditWasInsertion: true, top: top) == nil)
    }

    /// Typing through a completion keeps the rest of it, in the case it was typed in.
    @Test func completionMovesAlongAsItIsTyped() throws {
        let c = try #require(InlineAutocomplete.completion(for: "Git", lastEditWasInsertion: true, top: top))
        let next = try #require(c.advanced(to: "GitH"))
        #expect(next.typed == "GitH")
        #expect(next.completion == "ub.com")
        #expect(next.url == c.url)
        #expect(c.advanced(to: "Gitl") == nil)
        #expect(c.advanced(to: "Gi") == nil)
        #expect(c.advanced(to: "Github.com") == nil)
        #expect(c.advanced(to: "Github.com/a") == nil)
    }
}

/// What keeps the list from shrinking and growing back on every keystroke.
@Suite struct HeldRemoteTests {
    private func search(_ q: String, _ kind: SuggestionKind = .searchSuggestion) -> Suggestion {
        Suggestion(kind: kind, title: q, action: .search(q), score: 0)
    }

    private func results(_ q: String, remote: [String] = [], isComplete: Bool) -> SuggestResults {
        SuggestResults(query: q, local: [], primary: search(q, .searchQuery), remote: remote.map { search($0) },
                       inline: nil, isComplete: isComplete)
    }

    @Test func remoteRowsStayUntilTheNextOnesArrive() {
        let old = results("swi", remote: ["swift", "swiss air", "swim"], isComplete: true)
        let held = results("swif", isComplete: false).holdingRemote(from: old)
        #expect(held.query == "swif")
        #expect(held.remote.map(\.title) == ["swift", "swiss air", "swim"])
        #expect(!held.isComplete)
        // And through a second keystroke before any answer.
        #expect(results("swift ", isComplete: false).holdingRemote(from: held).remote.count == 3)
    }

    /// The list keeps its height when a suggestion is typed out, and every row still has its own id.
    @Test func aSuggestionTypedOutKeepsItsRow() {
        let old = results("swif", remote: ["swift", "swift ui"], isComplete: true)
        let held = results("swift", isComplete: false).holdingRemote(from: old)
        #expect(held.remote.map(\.title) == ["swift", "swift ui"])
        #expect(Set(held.all.map(\.id)).count == held.all.count)
    }

    @Test func finishedResultsReplaceThem() {
        let old = results("swi", remote: ["swift"], isComplete: true)
        #expect(results("swiz", isComplete: true).holdingRemote(from: old).remote.isEmpty)
        #expect(results("swiz", remote: ["swizzle"], isComplete: true).holdingRemote(from: old).remote.map(\.title) == ["swizzle"])
    }
}

@Suite struct ZeroStateTests {
    @Test func favouritesSortedAndNotRepeatedInTopSites() async {
        let e = engine(
            history: [
                HistoryEntry(url: url("https://github.com"), title: "GitHub", frecency: 50),
                HistoryEntry(url: url("https://news.ycombinator.com"), title: "HN", frecency: 30),
            ],
            favorites: [
                Favorite(url: url("https://github.com"), title: "GitHub", order: 1),
                Favorite(url: url("https://claude.ai"), title: "Claude", order: 0),
            ])
        let z = await e.zeroState()
        #expect(z.favorites.map(\.title) == ["Claude", "GitHub"])
        #expect(z.topSites.map { $0.url?.host() } == ["news.ycombinator.com"])
    }
}

@Suite struct SearchEngineParsingTests {
    @Test func googleShape() {
        let data = #"["swi",["swift","swiftui","swimming"]]"#.data(using: .utf8)!
        #expect(SearchEngine.google.parseSuggestions(data) == ["swift", "swiftui", "swimming"])
    }

    @Test func braveShape() {
        let data = #"{"type":"suggest","query":{"original":"swi"},"results":[{"query":"swift"},{"query":"swiftui"}]}"#.data(using: .utf8)!
        #expect(SearchEngine.brave(apiKey: "x").parseSuggestions(data) == ["swift", "swiftui"])
    }

    @Test func additionalEnginesHaveStableIdentifiersAndSearchURLs() throws {
        #expect(SearchEngine.allCases.map(\.identifier) == [
            "google", "duckDuckGo", "ecosia", "bing", "brave", "kagi", "startpage", "qwant", "swisscows",
        ])
        let query = "swift & privacy"
        let cases: [(SearchEngine, String, String, String)] = [
            (.ecosia, "www.ecosia.org", "/search", "q"),
            (.bing, "www.bing.com", "/search", "q"),
            (.brave(apiKey: ""), "search.brave.com", "/search", "q"),
            (.kagi, "kagi.com", "/search", "q"),
            (.startpage, "www.startpage.com", "/do/dsearch", "query"),
            (.qwant, "www.qwant.com", "/", "q"),
            (.swisscows, "swisscows.com", "/web", "query"),
        ]
        for (engine, host, path, parameter) in cases {
            let components = URLComponents(url: engine.searchURL(for: query), resolvingAgainstBaseURL: false)
            #expect(components?.host == host)
            #expect(components?.path == path)
            #expect(components?.queryItems?.contains { $0.name == parameter && $0.value == query } == true)
            let encoded = try JSONEncoder().encode(engine)
            #expect(try JSONDecoder().decode(SearchEngine.self, from: encoded) == engine)
        }
        let qwant = URLComponents(url: SearchEngine.qwant.searchURL(for: query), resolvingAgainstBaseURL: false)
        #expect(qwant?.queryItems?.contains { $0.name == "t" && $0.value == "web" } == true)
    }

    @Test func additionalSuggestionRequestsUseTheirOwnEndpoints() {
        let cases: [(SearchEngine, String)] = [
            (.ecosia, "ac.ecosia.org"),
            (.bing, "www.bing.com"),
            (.kagi, "kagi.com"),
            (.startpage, "www.startpage.com"),
            (.qwant, "api.qwant.com"),
            (.swisscows, "api.swisscows.com"),
        ]
        for (engine, host) in cases {
            let request = engine.suggestRequest(for: "swift")
            #expect(request.url?.host == host)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        }
        let anonymous = SearchEngine.brave(apiKey: "").suggestRequest(for: "swift")
        #expect(anonymous.url?.host == "search.brave.com")
        #expect(anonymous.value(forHTTPHeaderField: "X-Subscription-Token") == nil)
        let keyed = SearchEngine.brave(apiKey: "secret").suggestRequest(for: "swift")
        #expect(keyed.url?.host == "api.search.brave.com")
        #expect(keyed.value(forHTTPHeaderField: "X-Subscription-Token") == "secret")
        #expect(SearchEngine.bing.suggestRequest(for: "swift").value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Mozilla/5.0") == true)
        #expect(SearchEngine.swisscows.suggestRequest(for: "swift").url?.query?.contains("itemsCount=8") == true)
    }

    @Test func openSearchSuggestionShapes() {
        let data = #"["swift",["swift code","swiftui"]]"#.data(using: .utf8)!
        let engines: [SearchEngine] = [.ecosia, .bing, .kagi, .startpage, .brave(apiKey: "")]
        for engine in engines {
            #expect(engine.parseSuggestions(data) == ["swift code", "swiftui"])
        }
        let startpageObject = #"{"suggestions":["swift code","swiftui"]}"#.data(using: .utf8)!
        #expect(SearchEngine.startpage.parseSuggestions(startpageObject) == ["swift code", "swiftui"])
    }

    @Test func qwantSuggestionShape() {
        let data = #"{"status":"success","data":{"items":[{"value":"swift code","suggestType":0},{"value":"swiftui","suggestType":0}]}}"#.data(using: .utf8)!
        #expect(SearchEngine.qwant.parseSuggestions(data) == ["swift code", "swiftui"])
    }

    @Test func swisscowsSuggestionShape() {
        let data = #"["swift code","swiftui"]"#.data(using: .utf8)!
        #expect(SearchEngine.swisscows.parseSuggestions(data) == ["swift code", "swiftui"])
    }

    @Test func identifierResolutionPreservesBraveKey() {
        let current = SearchEngine.brave(apiKey: "local")
        #expect(SearchEngine.named("brave", preserving: current) == current)
        #expect(SearchEngine.named("ecosia", preserving: current) == .ecosia)
        #expect(SearchEngine.named("futureSearchEngine", preserving: current) == nil)
    }
}

@Suite struct CommandTests {
    let commands = [
        BrowserCommand(id: "close-others", title: "Close Other Tabs", keywords: ["tabs"]),
        BrowserCommand(id: "settings", title: "Settings", keywords: ["preferences"]),
    ]

    @Test func matchesTitleWordsAndKeywords() async {
        let cmds = commands
        let p = CommandProvider(commands: { cmds })
        #expect(await p.suggestions(for: "close", limit: 5).first?.action == .command(id: "close-others"))
        #expect(await p.suggestions(for: "other tab", limit: 5).first?.action == .command(id: "close-others"))
        #expect(await p.suggestions(for: "pref", limit: 5).first?.action == .command(id: "settings"))
    }

    @Test func singleLetterNeverMatchesCommands() async {
        let cmds = commands
        let p = CommandProvider(commands: { cmds })
        #expect(await p.suggestions(for: "s", limit: 5).isEmpty)
    }

    @Test func hostPrefixStillBeatsCommand() async {
        let cmds = [BrowserCommand(id: "settings", title: "Settings")]
        let index = InMemoryHistoryIndex([HistoryEntry(url: URL(string: "https://setlist.fm")!, title: "setlist.fm", frecency: 1)])
        let e = SuggestEngine(localProviders: [HistoryProvider(index: index), CommandProvider(commands: { cmds })],
                              remote: nil, history: index, favorites: { [] }, openTabs: { [] })
        let r = await e.localResults(for: "set", lastEditWasInsertion: true)
        #expect(r.local.first?.kind == .history)
    }
}
