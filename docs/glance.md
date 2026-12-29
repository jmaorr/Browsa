# Peek (called Glance in the code)

Shift-click or Option-click a link to look at it in a card over the page (Arc's Peek, Zen's Glance). Esc or a
click outside closes it. The page fills the whole card. Glass buttons on the card's right edge close it, open it
as a tab (⌘Return too) or open it in Split View; Back and Forward join them once there's somewhere to go. The
address and Reload are in a glass bar at the bottom, which shows for three seconds and again when the pointer is
near (always while loading, or when the page isn't secure). Links inside stay in the card; ⌘-click and new windows become tabs. Private tabs peek privately.

Code: `WebKitPage.wantsPeek` decides which clicks count, `NavigationRequest.wantsGlance` carries it (http(s)
links only, before Safari's option-click download), `TabController.page(_:decide:)`, `Mac/Sources/Views/Glance.swift`.

Not yet: hover-and-hold preview, peeking from the sidebar or ⌘K results, a setting for the modifier.
