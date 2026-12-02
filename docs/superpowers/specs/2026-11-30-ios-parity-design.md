# iOS parity with the Mac: Spaces, favourites, pinned tabs and folders

Date: 30 November 2026. Status: agreed with Josh in conversation; mockups approved.
Mockups: https://claude.ai/artifact/ArARRp9x2DhshyGY3MAqHD (iPhone tab gallery, iPhone new tab sheet, iPad
landscape sidebar).

## Why

The Mac app's handling of Spaces, favourites, pinned tabs and folders is the tuned reference. The iOS app shares
the saved data types (`BrowserSnapshot` in `Packages/BrowserKit`) but has its own copy of every rule
(`BrowserState` on iOS, `Library` and `Browser` on the Mac), and the copies have drifted. Sync between devices
is coming next (see the sync design). Syncing Mac data into an iOS app that can't show folders, and that treats
favourites differently, would look broken. So iOS is brought into line first.

## Goals

- On iOS, favourites, pinned tabs, folders and Spaces behave as they do on the Mac.
- The rules live once, in `BrowserKit`, and both apps call them, so they can't drift again.
- Each device size gets a layout that suits it: iPhone, iPad portrait, iPad landscape and Duo unfolded.

## Not goals

- Changing how the Mac behaves or looks. The Mac may be refactored to call shared code, with no change a user
  can see.
- Mac-only features that have no place on a touch device in this pass: split view, multiple windows, Space
  Routing, Glance, Live Folder set-up, profiles and their cookie isolation, the Agent Space.
- Accounts and sync. Those are separate designs.

## What would make this a failure

- A Mac user notices any change in behaviour.
- A Space saved by the Mac loses its folders, theme or favourite tabs after iOS opens and saves it.
- The two apps still each have their own copy of a rule after this work.

## Behaviour on iOS after this work

### Favourites

- One global list, shown as tiles without labels, in the same style as the Mac sidebar grid. An accessibility
  label carries the name.
- Shown in three places: the top of the sidebar, the top of the tab gallery, and the new tab sheet.
- Tapping a tile follows the Mac rule (`Browser.open(_:)`): go to the tab that favourite owns in the current
  Space; else to a listed tab already on that address; else open a new tab and mark it as owned by the
  favourite (`favoriteID`).
- A tab owned by a favourite is not listed under Today (`Space.listedToday`), and the tile is lit while that tab
  is the current one.
- Removing a favourite turns its tabs back into ordinary Today tabs.
- Long press on a tile: Open in New Tab, Copy Link, Rename, Remove. Rename stays, and the Mac gains nothing
  here; `customName` is already in the shared type.
- Drag to reorder tiles. Dragging a tab onto the tiles makes it a favourite; dragging a tile into the list
  turns it into a tab. If drag between sections proves too fiddly on iPhone, the same moves are offered in the
  long-press menu ("Add to Favourites", "Move to Pinned", "Move to Today"), and the menu items exist either way.

### Pinned tabs and folders

- Pinned tabs are rows with a site icon and a title, as on the Mac. The favicon-tile grid in the iOS sidebar
  and the capsule row in the gallery go.
- Folders show, open and close, and nest, reading and writing `pinnedLayout` through the same shared functions
  the Mac uses. `isOpen` is saved, as on the Mac.
- A folder can be created, renamed and deleted on iOS, and a pinned tab can be moved into or out of one, from
  the row's long-press menu ("Move to" with the folder list, "New Folder").
- Pinned rows can be reordered by drag within their level.
- Live Folders show their items and unread marks and can be opened and closed. Setting one up stays on the Mac.
- Closing a pinned tab unloads it, as now.

### Spaces

- Create a Space from the Space switcher's menu as well as Settings; the new Space becomes current (Mac rule).
- Reorder Spaces in Settings. Private stays last.
- Any SF Symbol the Mac picker offers can be chosen. The Space's colour comes from `themeHue` and `themeShade`
  when the Mac set them, with `colorIndex` as the fallback, so a hue picked on the Mac shows on iOS. iOS gets
  the Mac's eight hue presets; the free hue strip and forced light or dark appearance stay Mac-only to edit
  but are respected when shown.
- Long press on a Space icon: rename, colour, delete.
- A Space named in the Mac's `agentSpaceID` is not known to iOS yet; that is handled in the sync design.

### New tabs

- The new tab sheet shows favourites tiles, then "Pinned in <Space>" rows with folders, then recent tabs.
- Return on an empty field makes a blank tab, as on the Mac.
- The "new tabs open below the current tab" setting is honoured on iOS and offered in iOS Settings.
- Links and popups: a tab opened from a page goes directly after its opener, keeping the order a run of links
  was opened in (the Mac's `indexForChild`).

### Closing, archive, recently closed

- Closing a tab picks the next tab by the Mac rule: back to the opener if you came straight from it, else the
  tab below, then above, then the last pinned tab.
- Archive-after options become one list on both apps: 6 hours, 12 hours, 24 hours, 48 hours, 7 days, 30 days,
  Never. Default stays 12 hours.
- Recently closed keeps 30 and reopens a tab where it was, on both.
- "Clear Tabs" (close the other Today tabs) is offered in the gallery and the sidebar.
- A tab can be renamed, duplicated and moved to another Space from its menu.

### Tab gallery (compact width: iPhone, Duo folded)

- Top to bottom: Space name, favourites tiles, pinned rows with folders, a divider, Today as thumbnail cards
  in two columns. Bottom bar: Done, Space switcher, new tab.
- Only Today tabs get thumbnails.
- On opening, the gallery is already scrolled so the current tab's card is centred, and the zoom-out lands on
  it. If the current tab is pinned or a favourite, the gallery opens at the top with that row or tile lit.
  Switching Space inside the gallery centres that Space's own selected tab.

### Sidebar (regular width)

- iPad landscape and Duo unfolded: docked sidebar, top to bottom: address, favourites tiles, pinned rows with
  folders, divider, New Tab row, Today rows, then Space switcher and a "…" menu (New Space, New Private Tab,
  Archived Tabs, Settings).
- iPad portrait: the same sidebar, sliding over the page, as now.

## How it is built

- The rules move out of the two state owners into platform-neutral code in `BrowserCore`, written as functions
  over the shared model (`Space`, `BrowserTab`, `Favorite`, `PinnedNode`, `BrowserSettings`): add, delete and
  reorder a Space; open a favourite; add and remove a favourite; pin and unpin; folder edits; where a new tab
  goes; which tab follows a close; archive; recently closed. Each has unit tests in `BrowserCoreTests`.
- iOS `BrowserState` and Mac `Library`/`Browser` call these. Mac-only layers (windows, `windowKey`, split view,
  routing) stay in the Mac target and wrap the shared calls.
- The Mac folder functions in `Library+PinnedFolders.swift` move to `BrowserCore` so iOS can use them.
- iOS views are rewritten to the mockups: `SidebarView`, `TabGridView`, `NewTabSheet`, `StartPage`,
  Settings › Spaces.
- The Mac refactor is done only where it removes a duplicated rule, and each step keeps the Mac building and
  its tests passing.

## Left to the builder

- Exact animation and drag mechanics on iOS, within the approved layouts.
- Whether a rule moves as a free function, a type extension or a small value type.
- The order of the work, provided the Mac never changes behaviour.

## Calls made without Josh (for him to check)

- Favourite rename stays on iOS; the Mac is not given a rename UI in this pass.
- Forced light/dark and the free hue strip are respected on iOS but not editable there.
- Live Folder set-up stays Mac-only.
- The merged archive-after list (six periods plus Never).
- Menu items as the fallback wherever drag between sections is awkward on iPhone.

## Revisions after co-review (30 Nov)

- Live Folders are not shown on iOS in this pass, and their logic stays on the Mac. iOS carries `pinnedLayout`
  through untouched for any folder with a `live` source and shows only ordinary folders. This replaces the
  "Live Folders show their items and unread marks" line above.
- The shared archive-after list (6 h, 12 h, 24 h, 48 h, 7 days, 30 days, Never) is used on iOS. The Mac's
  picker keeps its current options until Josh decides, since changing it is a change a Mac user would see.
- A tab brought back from recently closed keeps its own id on both apps, as the Mac always did (reversed on
  1 Dec after review: a new id broke reopening two tabs in place and going back to a reopened opener; the sync
  server revives a deleted id when it's created again).
- Both apps recreate a default Space instead of crashing if a saved state ever has no ordinary Space.
- Shared rules take the Mac's per-window facts (which tabs a window lists, which are on screen anywhere) as
  arguments, so the Mac's results are unchanged; iOS, with one window, leaves them out.
- Gallery opening, after review of stage 2: the zoom flies only once the current card's frame has settled and
  the card is centred in the scroll view, checked once per display frame against the scroll view's own offset
  (`GalleryLanding`), and fades as a last resort. A card in the first or last rows can't be centred, because a
  scroll view can't go past its ends; when the scroll view is at that end, landing on the card where it sits is
  the intended behaviour. A card merely on screen is not enough, since the scroll may not have arrived yet.
  Changed on 3 Dec 2026: that check never passed on a phone, so the zoom timed out and the gallery snapped in.
  SwiftUI's request to open on the card arrived late or a row out, and the scroll view's limits were read from
  a size that leaves out the safe area. The gallery now scrolls the card into place itself, to an offset
  `GalleryLanding` works out, and flies when the card has settled there.
- A favourite tile's menu has Move to Pinned and Move to Today (`FavoriteRules.moveOut`): the tile goes and its
  tab in the current Space becomes a pinned tab (end of the pinned) or a Today tab (top of Today), opened first
  if the tile had none there.
