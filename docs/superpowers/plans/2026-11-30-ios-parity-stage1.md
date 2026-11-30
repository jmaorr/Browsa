# iOS parity, stage 1: shared rules

Design: `docs/superpowers/specs/2026-11-30-ios-parity-design.md`. This stage moves the rules only. The iOS views are
rewritten in a later stage; here they change only where a model change would otherwise show wrongly (a Today list
that must leave out favourite tabs, a favourite tile that must use the favourite rule).

## Where the rules go

New platform-neutral files in `Packages/BrowserKit/Sources/BrowserCore` (no `#if os`), each with tests in
`Packages/BrowserKit/Tests/BrowserCoreTests`, written test first:

| file | rules |
|---|---|
| `SpaceRules.swift` | add a Space (name "Space N", first unused colour, Private stays last), delete (never the last regular one; forgets it as the external-links Space), reorder (by id or by offsets of the regular list; Private stays last) |
| `SpaceColors.swift` | a Space's colour: `themeHue`/`themeShade` when set, `colorIndex` as the fallback; the eight hue presets; the HSL maths. Platform-neutral numbers that each app turns into its own colour type |
| `FavoriteRules.swift` | is it a favourite, add, remove (owned tabs become Today tabs again), rename, reorder (before a tile, or by offsets), and what opening one does (owned tab in this Space, else a listed tab on that address, else a new tab marked with `favoriteID`) |
| `TabRules.swift` | pin/unpin, drag a tab before another (or to the end of a section), move a tab to another Space, reorder the listed Today list by offsets |
| `TabPlacement.swift` | where a new tab goes (top, or below the current tab with `newTabsBelowCurrent`) and where a child tab goes (after its opener, keeping a run of links in order: the Mac's `indexForChild`) |
| `CloseRules.swift` | which tab is shown after a close: back to the opener if you came straight from it, else below, above, then the last pinned tab; a pinned tab just unloads |
| `RecentlyClosed.swift` | keep the last 30 closed tabs with where each sat, and the index to reopen one in place |
| `ArchiveRules.swift` | the one list of archive-after periods (6h, 12h, 24h, 48h, 7 days, 30 days, Never; default 12h) and which Today tabs are stale |
| `PinnedFolders.swift` (existing) gains `Space` methods | the Mac's `Library+PinnedFolders.swift` edits: set the layout (keeping `pinned` in sidebar order), create, rename, delete, open/close, move (reorder within a level, into and out of a folder, nesting) |

## Order

1. Spaces, then colours (no dependencies).
2. Favourites.
3. Pin/unpin and moving tabs, then pinned folder edits.
4. New tab placement, then close successor, then recently closed.
5. Archive and the archive-after list.
6. iOS `BrowserState` switched over to every rule above, and given the methods the later view stage needs
   (folders, rename, duplicate, move to Space, reorder Spaces, open a favourite, blank tab on Return).
7. The Mac switched over rule by rule where the result is provably the same: each step builds with
   `tools/dev.sh check`. Anything not provably the same stays and is listed as "not yet shared".

## Checks at the end

- `cd Packages/BrowserKit && swift test`
- `tools/dev.sh check`
- `xcodebuild` of the `Browsa` scheme for `generic/platform=iOS Simulator`, derived data in `.build/`.
