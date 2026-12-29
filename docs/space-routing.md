# Space Routing

Sites that always open in a given Space, the Space you're in, or a little window, like Arc's Air Traffic Control and
Zen's Space Routing. One list covers the tabs you open and the links you click in other apps.

- Off by default. Its page in the Library turns it on (Settings › General › Links goes there), and so does adding a rule
  from ⌘K ("Always Open github.com in Work", or "…github.com/acme in <this Space>" for one org).
- **Routing sets**: a set is a list of sites plus where they open. The first time routing goes on,
  Browsa adds its Work tools and Watching and social sets for Spaces named like Work and Personal.
  "Add Set…" adds another of Browsa's sets, an empty one, or imports one from a file (JSON:
  `{"browsaRoutingSet": 1, "name": "…", "sites": ["…"]}`; Export writes the same). Click a set's row to
  open it; addresses edit in place; each site's ··· menu moves it to another set or a new one, or
  removes it. A set made from Browsa's can be restored to Browsa's version.
- **Custom rules**: one address and where it opens. They beat sets, and a more
  specific address (with a path, longer host) beats a shorter one.
- **Where a site opens**: a Space, "Current Space" or "Little Window". Current Space keeps a site out of a wider rule, and
  keeps its links from other apps out of the Space such links usually go to. Little Window is only for links from other
  apps; a tab you open yourself stays where you are.
- An address is checked against the link's site and path only. A Space can have its own sign-ins, so
  `example.com/?next=meet.google.com` doesn't open where meet.google.com does.
- A link from another app that nothing claims follows Settings › General › Links: a Space, or a little window.
- New tabs (⌘T, ⌘-click) and links from other apps follow the rules. Links you follow inside a
  tab never move, private tabs never move, Favourites (shared by every Space) open where you are, and sign-in and checkout pages (accounts.google.com, PayPal,
  Stripe Checkout…) stay next to the tab that opened them.
- The first time a site moves, a toast says so with "Keep in <Space>", which takes that site out of its
  set (or removes the rule) and moves the tab back. ⌘K › "Stop Routing …" does the same later.

State lives in UserDefaults (`spaceRoutingEnabled`, `spaceRoutingSetList`, `spaceRoutes`,
`spaceRoutingSeeded`, `spaceRoutingAnnounced`). Code: the rules are `SpaceRoutes.swift` in
BrowserCore (tests `SpaceRoutesTests.swift`), kept by `Mac/Sources/State/SpaceRouting.swift` and edited in
`Mac/Sources/Views/SpaceRoutingSettings.swift`. Used by `Browser.newTab`, `Browser.openExternal` and
`Library.openExternalInLittleWindow`.

Not yet: route by the app a link came from (Slack → Work), sets pushed by an organisation, sync.

## Coming from Arc

Importing Arc with its spaces brings its Air Traffic Control routes as custom rules, from `StorableLinkRouting.json`
beside its sidebar file. The layout isn't documented, so anything unfamiliar is left out.

- Arc looks for text anywhere in an address. Browsa goes by site, so "figma" or "/invoices" can't come along, and an "is
  equal to" route also covers the pages under its address.
- In Arc routes only apply to links from other apps. Here they apply to new tabs too.
- They never replace a rule you have, and turn Space Routing on without Browsa's own sets. If you'd turned it off, it
  stays off with the rules waiting.
- Arc's "everything else" choice isn't imported.

## Email links

Settings › General › Links › "Open email links in": the Mac's mail app, another app, or a website (Gmail, Outlook and
others, or an address of your own with `%s` where the email goes). A website opens as a new tab, so a rule for it decides
its Space. Code: `Mac/Sources/State/EmailLinks.swift`.
