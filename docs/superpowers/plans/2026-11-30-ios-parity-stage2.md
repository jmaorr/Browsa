# iOS parity, stage 2: the iOS views

Design: `docs/superpowers/specs/2026-11-30-ios-parity-design.md` (with its "Revisions after co-review": no Live
Folders on iOS). Stage 1 put the rules in `BrowserCore` and gave iOS `BrowserState` the methods views need. This
stage rewrites the iOS views to the approved mockups. The Mac is not touched, apart from reading its Space symbol
list from `BrowserCore` (the list itself moves; the picker is unchanged).

## New logic, with tests in `BrowserCoreTests`

| file | what |
|---|---|
| `SpaceSymbols.swift` | the Mac's list of Space icons, moved out of `Mac/Sources/Support/Style.swift`; the Mac's `SpacePalette.symbols` points at it |
| `GalleryRules.swift` | where the tab gallery opens: centred on the current tab's card when it is a listed Today tab, else at the top (a pinned or favourite tab, or none) |
| `PinnedListMoves.swift` | the pinned section as the iOS lists show it: a closed folder's tab count, which folders a row can be moved into, and turning a list reorder (row offsets) into a `PinnedPlace` that keeps the row at its own level |

`BrowserState` gains only what a view needs and lacks: the folder waiting to be named after "New Folder", and
setting a Space's icon and hue preset with a save.

## Views, in `App/Sources/Shell`

1. `FavoriteTiles.swift`: the one favourites grid. Four across, no labels (VoiceOver reads the name), lit while the
   tile's own tab is current. Tap opens (`open(_:)`); long press: Open in New Tab, Copy Link, Rename, Remove;
   drag to reorder (`reorderable()`). A compact one-row form for the new tab sheet while typing.
2. `PinnedList.swift`: pinned rows and ordinary folders (indent per level, chevron, folder icon, count when
   closed). Row menu: Unpin, Move to (folders, out of the folder, New Folder), Rename, Duplicate, Move to Space,
   Unload. Folder menu: Rename, Delete. Reorder within a level: `onMove` in the sidebar's list, `reorderable()`
   in the gallery. Folder open/closed is saved through `setPinnedFolder`.
3. `SpaceSwitcher.swift`: the row of Space icons shared by the sidebar and the gallery. Long press: Rename,
   Colour (the eight presets), Delete (confirmed); Private: Close Private Tabs.
4. `SidebarView`: address, favourites, pinned, divider, New Tab (Clear Tabs in its menu), Today, then the Space
   switcher and a "…" menu (New Space, New Private Tab, Archived Tabs, Settings). The pinned favicon grid goes.
5. `TabGridView`: Space name and tab count, favourites, pinned, divider, Today cards in two columns; bottom bar
   Done, Space switcher, new tab. Opens already scrolled to its target (`GalleryRules`) through a
   `ScrollPosition` set before the gallery is shown, so the zoom lands on a card that is already in place.
   Switching Space in the gallery moves to that Space's target. The capsule row of pinned tabs goes.
6. `NewTabSheet`: favourites, "Pinned in <Space>", recent tabs (then frequently visited, as before).
7. `StartPage` uses the favourites grid; Settings › Spaces gets a page per Space: name, icon (the shared list),
   colour (presets), delete; the list keeps add and reorder.

Menu items are the supported way to move things between sections; drag is only used to reorder within one.

## Checks

- `cd Packages/BrowserKit && swift test`
- `xcodegen generate --quiet`, then the `Browsa` scheme for `generic/platform=iOS Simulator` with derived data in
  `.build/ios-sim` (compile only; the app is not installed or run).
- `tools/dev.sh check` (the Mac still compiles with the moved symbol list).
