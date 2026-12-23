import Foundation
import Testing
@testable import BrowserCore

@Suite struct SharedPinsTests {
    let work = UUID(), home = UUID()

    func pin(_ id: UUID, _ url: String, key: UUID? = nil) -> SharedPins.Pin {
        SharedPins.Pin(id: id, key: key, url: URL(string: url), title: url)
    }

    func space(_ id: UUID, _ pins: [SharedPins.Pin], tree: [PinnedNode]? = nil) -> SharedPins.SpaceInput {
        SharedPins.SpaceInput(id: id, pins: pins, tree: tree ?? pins.map { .tab($0.id) })
    }

    func output(_ r: (spaces: [SharedPins.SpaceOutput], shared: SharedPins.Shared), _ id: UUID) -> SharedPins.SpaceOutput {
        r.spaces.first { $0.id == id }!
    }

    /// The result fed back in, as the Mac would read its Spaces next time.
    func next(_ r: (spaces: [SharedPins.SpaceOutput], shared: SharedPins.Shared)) -> [SharedPins.SpaceInput] {
        r.spaces.map { SharedPins.SpaceInput(id: $0.id, pins: $0.pins, tree: $0.tree) }
    }

    @Test func copyIDsAreStableAndDifferPerSpace() {
        let key = UUID()
        #expect(SharedPins.copyID(of: key, in: work) == SharedPins.copyID(of: key, in: work))
        #expect(SharedPins.copyID(of: key, in: work) != SharedPins.copyID(of: key, in: home))
        #expect(SharedPins.copyID(of: key, in: work) != key)
    }

    @Test func switchingOnPutsEverySpacesPinsTogether() {
        let a = UUID(), b = UUID(), c = UUID()
        let r = SharedPins.reconcile([space(work, [pin(a, "https://linear.app"), pin(b, "https://mail.google.com/")]),
                                      space(home, [pin(c, "https://mail.google.com")])],
                                     shared: nil, active: work)
        let w = output(r, work), h = output(r, home)
        // Gmail was pinned in both: the same pin now, each Space keeping its own tab.
        #expect(w.pins.map(\.id) == [a, b])
        #expect(h.pins.map(\.id) == [SharedPins.copyID(of: a, in: home), c])
        #expect(h.pins[1].key == b)
        #expect(w.removed.isEmpty && h.removed.isEmpty)
    }

    @Test func pinningUnpinningAndReorderingReachEverySpace() {
        let a = UUID(), b = UUID()
        var r = SharedPins.reconcile([space(work, [pin(a, "https://a.com")]), space(home, [])], shared: nil, active: work)
        // Pin b at home.
        var inputs = next(r)
        inputs[1].pins.append(pin(b, "https://b.com"))
        inputs[1].tree.append(.tab(b))
        r = SharedPins.reconcile(inputs, shared: r.shared, active: home)
        #expect(output(r, work).pins.map(\.key) == [a, b])
        #expect(output(r, work).pins[1].id == SharedPins.copyID(of: b, in: work))
        #expect(output(r, work).pins[1].url == URL(string: "https://b.com"))

        // Reorder at work.
        inputs = next(r)
        inputs[0].tree.reverse()
        r = SharedPins.reconcile(inputs, shared: r.shared, active: work)
        #expect(output(r, home).pins.map(\.key) == [b, a])

        // Unpin a at home: it goes from work too.
        inputs = next(r)
        let homeA = inputs[1].pins.first { $0.key == a }!.id
        inputs[1].pins.removeAll { $0.id == homeA }
        inputs[1].tree.removeAll { $0.id == homeA }
        r = SharedPins.reconcile(inputs, shared: r.shared, active: home)
        #expect(output(r, work).pins.map(\.key) == [b])
        #expect(output(r, work).removed == [a])
    }

    @Test func aNewSpaceGetsThePins() {
        let a = UUID(), fresh = UUID()
        var r = SharedPins.reconcile([space(work, [pin(a, "https://a.com")])], shared: nil, active: work)
        var inputs = next(r)
        inputs.append(space(fresh, []))
        r = SharedPins.reconcile(inputs, shared: r.shared, active: fresh)
        #expect(output(r, work).pins.map(\.id) == [a])
        #expect(output(r, fresh).pins.map(\.id) == [SharedPins.copyID(of: a, in: fresh)])
    }

    @Test func copiesFromAnotherMacAreRecognised() {
        let a = UUID()
        // This Mac shares pins; another Mac pinned a and made its copy at home, both arriving without keys.
        var r = SharedPins.reconcile([space(work, []), space(home, [])], shared: nil, active: work)
        var inputs = next(r)
        inputs[0].pins = [pin(a, "https://a.com")]
        inputs[0].tree = [.tab(a)]
        let copy = SharedPins.copyID(of: a, in: home)
        inputs[1].pins = [pin(copy, "https://a.com/elsewhere")]
        inputs[1].tree = [.tab(copy)]
        r = SharedPins.reconcile(inputs, shared: r.shared, active: work)
        #expect(output(r, work).pins.map(\.id) == [a])
        #expect(output(r, home).pins.map(\.id) == [copy])
        #expect(output(r, home).pins[0].key == a)
    }

    @Test func foldersAreSharedWithAnIDForEachSpace() {
        let a = UUID(), f = UUID()
        let tree: [PinnedNode] = [.folder(PinnedFolder(id: f, name: "Work", children: [.tab(a)]))]
        let r = SharedPins.reconcile([space(work, [pin(a, "https://a.com")], tree: tree), space(home, [])],
                                     shared: nil, active: work)
        let h = output(r, home)
        guard case .folder(let copy)? = h.tree.first else { Issue.record("no folder"); return }
        #expect(copy.id == SharedPins.copyID(of: f, in: home))
        #expect(copy.name == "Work")
        #expect(PinnedOutline.tabIDs(h.tree) == [SharedPins.copyID(of: a, in: home)])
        #expect(output(r, work).tree == tree)

        // Fed back, nothing changes.
        let again = SharedPins.reconcile(next(r), shared: r.shared, active: home)
        #expect(again.spaces == r.spaces)
    }

    @Test func liveFoldersStayInTheirSpace() {
        let a = UUID(), item = UUID(), live = UUID()
        let feed = PinnedFolder(id: live, name: "Blog", children: [.tab(item)],
                                live: LiveSource(kind: .githubPullRequests))
        let tree: [PinnedNode] = [.folder(feed), .tab(a)]
        let r = SharedPins.reconcile([space(work, [pin(item, "https://blog.example/1"), pin(a, "https://a.com")], tree: tree),
                                      space(home, [])], shared: nil, active: work)
        #expect(output(r, work).tree == tree)
        #expect(output(r, work).pins.map(\.id) == [item, a])
        #expect(output(r, home).pins.map(\.key) == [a])
    }

    @Test func aLiveFolderInsideAFolderStaysPut() {
        let a = UUID(), item = UUID(), f = UUID(), live = UUID()
        let feed = PinnedFolder(id: live, name: "Pulls", children: [.tab(item)], live: LiveSource(kind: .githubPullRequests))
        let tree: [PinnedNode] = [.folder(PinnedFolder(id: f, name: "Work", children: [.tab(a), .folder(feed)]))]
        let r = SharedPins.reconcile([space(work, [pin(a, "https://a.com"), pin(item, "https://github.com/x/1")], tree: tree),
                                      space(home, [])], shared: nil, active: work)
        #expect(output(r, work).tree == tree)
        #expect(output(r, work).removed.isEmpty)
        #expect(PinnedOutline.tabIDs(output(r, home).tree) == [SharedPins.copyID(of: a, in: home)])
    }

    @Test func renamesAreShared() {
        let a = UUID()
        var r = SharedPins.reconcile([space(work, [pin(a, "https://a.com")]), space(home, [])], shared: nil, active: work)
        var inputs = next(r)
        inputs[1].pins[0].customTitle = "Tracker"
        r = SharedPins.reconcile(inputs, shared: r.shared, active: home)
        #expect(output(r, work).pins[0].customTitle == "Tracker")
    }
}
