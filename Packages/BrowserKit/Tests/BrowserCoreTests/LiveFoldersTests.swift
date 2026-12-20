import Foundation
import Testing
@testable import BrowserCore

@Suite struct LiveFoldersTests {
    func item(_ key: String, _ date: TimeInterval? = nil) -> FetchedItem {
        FetchedItem(key: key, title: key.uppercased(), url: URL(string: "https://example.com/\(key)")!,
                    date: date.map { Date(timeIntervalSince1970: $0) })
    }

    @Test func firstFetchFillsTheFolderNewestFirst() {
        let source = LiveSource(kind: .feed(url: URL(string: "https://example.com/feed")!))
        let plan = LiveFolders.plan(source, fetched: [item("a", 1), item("b", 3), item("c", 2)], inFolder: [])
        #expect(plan.source.items.map(\.key) == ["b", "c", "a"])
        #expect(plan.added.count == 3)
        #expect(plan.source.items.allSatisfy { $0.unread })
        #expect(plan.removed.isEmpty)
    }

    @Test func goneItemsLeaveUnlessKept() {
        let source = LiveSource(kind: .github(query: "is:pr"))
        let first = LiveFolders.plan(source, fetched: [item("a"), item("b"), item("c")], inFolder: [])
        let ids = Dictionary(uniqueKeysWithValues: first.source.items.map { ($0.key, $0.tabID) })
        // b merged, c merged but on screen.
        let next = LiveFolders.plan(first.source, fetched: [item("a"), item("d")],
                                    inFolder: Set(ids.values), keep: [ids["c"]!])
        #expect(next.removed == [ids["b"]!])
        #expect(Set(next.source.items.map(\.key)) == ["a", "c", "d"])
        #expect(next.added.map(\.key) == ["d"])
        // a keeps its tab.
        #expect(next.source.items.first { $0.key == "a" }?.tabID == ids["a"])
    }

    @Test func takenOutItemsDontComeBack() {
        let source = LiveSource(kind: .github(query: "is:pr"))
        let first = LiveFolders.plan(source, fetched: [item("a"), item("b")], inFolder: [])
        let a = first.source.items.first { $0.key == "a" }!.tabID
        let b = first.source.items.first { $0.key == "b" }!.tabID
        // a was dragged out of the folder.
        let next = LiveFolders.plan(first.source, fetched: [item("a"), item("b")], inFolder: [b])
        #expect(next.source.items.map(\.key) == ["b"])
        #expect(next.source.dismissed == ["a"])
        #expect(next.added.isEmpty)
        #expect(!next.removed.contains(a))
    }

    @Test func readStaysRead() {
        let source = LiveSource(kind: .github(query: "is:pr"))
        let first = LiveFolders.plan(source, fetched: [item("a")], inFolder: [])
        let a = first.source.items[0].tabID
        let read = LiveFolders.markingRead(a, in: first.source)!
        #expect(read.unreadCount == 0)
        #expect(LiveFolders.markingRead(a, in: read) == nil)
        let next = LiveFolders.plan(read, fetched: [item("a")], inFolder: [a])
        #expect(next.source.items[0].unread == false)
    }

    @Test func limitsHowManyItHolds() {
        let source = LiveSource(kind: .feed(url: URL(string: "https://example.com/feed")!))
        let plan = LiveFolders.plan(source, fetched: (0..<40).map { item("i\($0)") }, inFolder: [], limit: 25)
        #expect(plan.source.items.count == 25)
        #expect(plan.source.items.first?.key == "i0")
    }

    @Test func savesWithTheFolder() throws {
        let live = LiveSource(kind: .feed(url: URL(string: "https://example.com/feed")!),
                              items: [LiveItem(key: "a", tabID: UUID(), title: "A", url: URL(string: "https://example.com/a")!)])
        let layout: [PinnedNode] = [.folder(PinnedFolder(name: "Blog", live: live))]
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode([PinnedNode].self, from: data) == layout)
        // Folders saved before live folders still read.
        let old = #"[{"folder":{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","isOpen":true,"children":[]}}]"#
        let decoded = try JSONDecoder().decode([PinnedNode].self, from: Data(old.utf8))
        #expect(decoded.first?.folder?.live == nil)
    }

    @Test func aLiveKindFromANewerBrowsaLeavesAPlainFolder() throws {
        let tab = "1E2D3C4B-0000-4000-8000-000000000001"
        let newer = #"[{"folder":{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Later","isOpen":false,"children":[{"tab":"\#(tab)"}],"live":{"kind":{"somethingNew":{}},"items":[],"dismissed":[]}}},{"tab":"\#(tab)"}]"#
        let decoded = try JSONDecoder().decode([PinnedNode].self, from: Data(newer.utf8))
        // The folder and its tab are kept; only the source it can't read is dropped.
        #expect(decoded.count == 2)
        #expect(decoded.first?.folder?.name == "Later")
        #expect(decoded.first?.folder?.live == nil)
        #expect(decoded.first?.folder?.children == [.tab(UUID(uuidString: tab)!)])
    }

    @Test func readsRSS() throws {
        let rss = """
        <?xml version="1.0"?><rss version="2.0"><channel><title>A Blog</title>
        <item><title>First &amp; best</title><link>https://example.com/1</link><guid>g1</guid>
        <pubDate>Mon, 23 Nov 2026 10:00:00 +0000</pubDate></item>
        <item><title><![CDATA[Second <b>post</b>]]></title><link>/2</link></item>
        </channel></rss>
        """
        let feed = try #require(FeedParser.parse(Data(rss.utf8), base: URL(string: "https://example.com/feed")))
        #expect(feed.title == "A Blog")
        #expect(feed.items.map(\.title) == ["First & best", "Second post"])
        #expect(feed.items[0].key == "g1")
        #expect(feed.items[0].date != nil)
        #expect(feed.items[1].url.absoluteString == "https://example.com/2")
    }

    @Test func readsAtom() throws {
        let atom = """
        <?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Channel</title>
        <link href="https://example.com/"/>
        <entry><title>Video</title><id>yt:video:1</id><link rel="alternate" href="https://example.com/watch?v=1"/>
        <published>2026-11-20T08:00:00+00:00</published></entry></feed>
        """
        let feed = try #require(FeedParser.parse(Data(atom.utf8)))
        #expect(feed.title == "Channel")
        #expect(feed.items.count == 1)
        #expect(feed.items[0].url.absoluteString == "https://example.com/watch?v=1")
        #expect(feed.items[0].key == "yt:video:1")
    }

    @Test func htmlIsNotAFeedButLeadsToOne() {
        let html = #"<html><head><link rel="alternate" type="application/rss+xml" title="RSS" href="/feed.xml"><link rel="stylesheet" href="a.css"></head></html>"#
        #expect(FeedParser.parse(Data(html.utf8)) == nil)
        #expect(FeedDiscovery.feedLinks(inHTML: html, base: URL(string: "https://example.com/blog/")!)
                    == [URL(string: "https://example.com/feed.xml")!])
    }

    @Test func readsGitHubSearch() throws {
        let json = #"{"total_count":1,"items":[{"html_url":"https://github.com/o/r/pull/7","title":"Fix it","number":7,"updated_at":"2026-11-23T01:02:03Z","repository_url":"https://api.github.com/repos/o/r"}]}"#
        let items = try GitHubSearch.items(from: Data(json.utf8))
        #expect(items.map(\.title) == ["Fix it · r#7"])
        #expect(items[0].key == "https://github.com/o/r/pull/7")
    }

    @Test func readsGitHubDashboardJSON() throws {
        let json = #"{"payload":{"pullsDashboardSurfaceContentRoute":{"results":[{"number":12,"title":"Add &amp; fix","permalink":"https://github.com/o/r/pull/12","repoNameWithOwner":"o/r","state":"OPEN","isDraft":false,"mergedAt":null,"updatedAt":"2026-11-23T01:02:03Z"},{"number":9,"title":"Old","permalink":"https://github.com/o/r/pull/9","state":"MERGED","mergedAt":"2026-11-20T00:00:00Z"}]}}}"#
        let result = GitHubPulls.read(Data(json.utf8), status: 200, finalURL: URL(string: "https://github.com/pulls"))
        let items = try result.get()
        #expect(items.map(\.title) == ["Add & fix · r#12"])
        #expect(items[0].key == "https://github.com/o/r/pull/12")
    }

    @Test func gitHubSignedOutReadsAsSuch() {
        let notJSON = #"{"error":"Couldn’t authenticate you"}"#
        #expect(GitHubPulls.read(Data(notJSON.utf8), status: 404, finalURL: URL(string: "https://github.com/pulls")) == .failure(.notSignedIn))
        #expect(GitHubPulls.read(Data("<html>".utf8), status: 200, finalURL: URL(string: "https://github.com/login")) == .failure(.notSignedIn))
        #expect(GitHubPulls.read(Data("slow down".utf8), status: 429, finalURL: nil) == .failure(.rateLimited))
    }

    @Test func readsGitHubClassicList() throws {
        let html = #"<html><meta name="user-login" content="josh"><div class="js-issue-row"><svg class="octicon octicon-git-pull-request"></svg><a href="/o/r/pull/3" data-hovercard-type="pull_request" class="markdown-title">Tidy <code>x</code></a></div></html>"#
        let items = try GitHubPulls.read(Data(html.utf8), status: 200, finalURL: URL(string: "https://github.com/pulls")).get()
        #expect(items.map(\.title) == ["Tidy x · r#3"])
    }

    @Test func gitHubFiltersPickTheirSearches() {
        #expect(GitHubPulls.queries(for: [.reviewRequests]) == [GitHubPulls.Filter.reviewRequests.query])
        #expect(GitHubPulls.queries(for: [.teamReviewRequests, .createdByMe]).count == 2)
        #expect(GitHubPulls.queries(for: [.teamReviewRequests, .createdByMe]).first == GitHubPulls.Filter.createdByMe.query)
        #expect(GitHubPulls.queries(for: []) == GitHubPulls.arcQueries)
    }

    @Test func pageFeedSkipsCommentFeeds() {
        let html = """
        <link rel="alternate" type="application/rss+xml" title="Blog » Comments Feed" href="/comments/feed">
        <link rel="alternate" type="application/rss+xml" title="Blog Feed" href="/feed">
        """
        #expect(FeedDiscovery.feedLinks(inHTML: html, base: URL(string: "https://example.com/")!).first?.absoluteString == "https://example.com/feed")
    }

    @Test func pullRequestsFilterByOwner() {
        let items = [
            FetchedItem(key: "1", title: "A", url: URL(string: "https://github.com/Acme/app/pull/1")!),
            FetchedItem(key: "2", title: "B", url: URL(string: "https://github.com/jmaorr/site/pull/2")!),
            FetchedItem(key: "3", title: "C", url: URL(string: "https://github.com/acme/api/pull/3")!),
        ]
        #expect(GitHubPulls.owners(in: items) == ["acme", "jmaorr"])
        #expect(GitHubPulls.hiding(["acme"], from: items).map(\.key) == ["2"])
        #expect(GitHubPulls.hiding([], from: items).count == 3)
    }

    @Test func readsGitLabMergeRequests() throws {
        let json = #"[{"iid":12,"title":"Fix login","web_url":"https://gitlab.com/acme/app/-/merge_requests/12","state":"opened","updated_at":"2026-12-04T18:42:27.000Z"},{"iid":9,"title":"Old","web_url":"https://gitlab.com/acme/app/-/merge_requests/9","state":"merged","updated_at":"2026-11-20T00:00:00.000Z"}]"#
        let items = try GitLabMergeRequests.items(from: Data(json.utf8))
        // Only the open one is listed, titled so projects tell apart, fractional seconds read.
        #expect(items.map(\.title) == ["Fix login · app!12"])
        #expect(items[0].key == "https://gitlab.com/acme/app/-/merge_requests/12")
        #expect(items[0].date == Date(timeIntervalSince1970: 1_796_409_747))
    }

    @Test func gitLabItemsOnlyLinkToGitLabMergeRequests() throws {
        let json = #"""
        [{"iid":1,"title":"Fine","web_url":"https://gitlab.com/acme/app/-/merge_requests/1","state":"opened"},
         {"iid":2,"title":"Elsewhere","web_url":"https://evil.example/acme/app/-/merge_requests/2","state":"opened"},
         {"iid":3,"title":"Plain http","web_url":"http://gitlab.com/acme/app/-/merge_requests/3","state":"opened"},
         {"iid":4,"title":"Not a merge request","web_url":"https://gitlab.com/acme/app/-/issues/4","state":"opened"},
         {"title":"No number","web_url":"https://gitlab.com/acme/app/-/merge_requests/5"},
         {"iid":6,"title":"Also fine","web_url":"https://gitlab.com/acme/team/lib/-/merge_requests/6","state":"opened"}]
        """#
        // The bad entries are left out; the good ones around them still come through.
        let items = try GitLabMergeRequests.items(from: Data(json.utf8))
        #expect(items.map(\.title) == ["Fine · app!1", "Also fine · lib!6"])
    }

    @Test func gitLabSignedOutReadsAsSuch() {
        #expect(GitLabMergeRequests.read(Data("{\"message\":\"401 Unauthorized\"}".utf8), status: 401) == .failure(.notSignedIn))
        #expect(GitLabMergeRequests.read(Data("slow down".utf8), status: 429) == .failure(.rateLimited))
        #expect(GitLabMergeRequests.read(Data("<html>".utf8), status: 200) == .failure(.unexpectedResponse))
        #expect(GitLabMergeRequests.readUser(Data("{\"message\":\"401 Unauthorized\"}".utf8), status: 401) == .failure(.notSignedIn))
    }

    @Test func readsGitLabUser() throws {
        let name = try GitLabMergeRequests.readUser(Data("{\"username\":\"josh\"}".utf8), status: 200).get()
        #expect(name == "josh")
    }

    @Test func gitLabFiltersPickTheirRequests() {
        #expect(GitLabMergeRequests.chosen([]) == GitLabMergeRequests.Filter.allCases)
        #expect(GitLabMergeRequests.chosen([.reviewRequests]) == [.reviewRequests])
        let created = GitLabMergeRequests.request(for: .createdByMe)!
        #expect(created.url?.absoluteString.contains("scope=created_by_me") == true)
        #expect(created.url?.absoluteString.contains("state=opened") == true)
        let assigned = GitLabMergeRequests.request(for: .assignedToMe)!
        #expect(assigned.url?.absoluteString.contains("scope=assigned_to_me") == true)
        // Review requests search by the signed-in user's username; without it there's no request.
        #expect(GitLabMergeRequests.request(for: .reviewRequests) == nil)
        let reviews = GitLabMergeRequests.request(for: .reviewRequests, reviewer: "josh")!
        #expect(reviews.url?.absoluteString.contains("reviewer_username=josh") == true)
    }

    @Test func gitLabPathsNameTheirProject() {
        #expect(GitLabMergeRequests.project(of: URL(string: "https://gitlab.com/acme/app/-/merge_requests/12")!) == "app")
        #expect(GitLabMergeRequests.project(of: URL(string: "https://gitlab.com/acme/team/app/-/merge_requests/12")!) == "app")
        #expect(GitLabMergeRequests.project(of: URL(string: "https://gitlab.com/acme/app/-/issues/12")!) == nil)
        #expect(GitLabMergeRequests.mergeRequestPath("/acme/app/-/merge_requests/12")?.iid == 12)
        #expect(GitLabMergeRequests.mergeRequestPath("/acme/app/-/merge_requests/12")?.project == "app")
        #expect(GitLabMergeRequests.mergeRequestPath("/acme/app/-/issues/12") == nil)
    }
}
