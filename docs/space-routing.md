# Space Routing

Sites that always open in a given Space, like Arc's Air Traffic Control and Zen's Space Routing.

- Off by default. Settings › Routing › "Open sites in their Space" turns it on, and so does adding a rule
  from ⌘K ("Always Open github.com in Work", or "…github.com/acme in <this Space>" for one org).
- **Routing sets**: a set is a list of sites plus the Space they open in. The first time routing goes on,
  Browsa adds its Work tools and Watching and social sets for Spaces named like Work and Personal.
  "Add Set…" adds another of Browsa's sets, an empty one, or imports one from a file (JSON:
  `{"browsaRoutingSet": 1, "name": "…", "sites": ["…"]}`; Export writes the same). Click a set's row to
  open it; addresses edit in place; each site's ··· menu moves it to another set or a new one, or
  removes it. A set made from Browsa's can be restored to Browsa's version.
- **Custom rules**: one address, one Space, each with its own Space picker. They beat sets, and a more
  specific address (with a path, longer host) beats a shorter one.
- New tabs (⌘T, ⌘-click) and links from other apps follow the rules. Links you follow inside a
  tab never move, private tabs never move, Favourites (shared by every Space) open where you are, and sign-in and checkout pages (accounts.google.com, PayPal,
  Stripe Checkout…) stay next to the tab that opened them.
- The first time a site moves, a toast says so with "Keep in <Space>", which takes that site out of its
  set (or removes the rule) and moves the tab back. ⌘K › "Stop Routing …" does the same later.

State lives in UserDefaults (`spaceRoutingEnabled`, `spaceRoutingSetList`, `spaceRoutes`,
`spaceRoutingSeeded`, `spaceRoutingAnnounced`). Code: `Mac/Sources/State/SpaceRouting.swift`, hooks in
`Browser.newTab` and `Browser.openExternal`.

Not yet: route by the app a link came from (Slack → Work), sets pushed by an organisation, sync.

## Air Traffic Control: links from other apps

Settings › Tabs & Windows › "Links from other apps" › Air Traffic Control. Each route says "the address contains" or "is
equal to" some text, and where such a link opens: a Space, the Space you're in, or a little window. "Everything else"
at the bottom is the same setting as "Open in" and "Use a little window" on the page behind it.

- Only links clicked in other apps use these. Tabs you open yourself follow Space Routing.
- A link is checked against the routes from the top, and the first that fits wins (drag to reorder). Then Space Routing,
  then "Everything else".
- "https://", "www.", capitals and a slash at the end don't matter. An empty route, or one to a deleted Space, is skipped.
- Importing from Arc with its spaces brings its routes, from `StorableLinkRouting.json` beside its sidebar file. The
  layout isn't documented: it was put together from other projects' descriptions, and anything unfamiliar is left out.
  Arc's own "everything else" choice isn't imported.

Kept in UserDefaults (`airTrafficRoutes`), on this Mac only. Code: `Mac/Sources/State/AirTrafficControl.swift` and
`LinkRoutes.swift` in BrowserCore, used by `Library.openExternalInLittleWindow` and `Browser.openExternal`.
