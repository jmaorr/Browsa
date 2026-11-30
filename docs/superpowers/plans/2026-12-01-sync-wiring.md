# Sync wiring: connecting `SyncClient` to the Mac and iOS apps

Date: 1 December 2026. Branch `claude/sync-wiring`. Builds on the sync client (`Packages/BrowserKit/Sources/Sync`,
its README) and the account (`Packages/BrowserKit/Sources/Account`, `docs/account.md`).

## The rule above all others

With no account on the device, or in a build with no account configuration (every Release build today), both
apps behave exactly as before: no extra work at launch, no new files, no network. Everything added here is
inert until `AccountManager` says this device is signed in.

How that is kept:

- **No configuration, no coordinator.** The apps make a `SyncCoordinator` only when
  `AccountManager.isAvailable` (a configuration was found). Release builds have none, so nothing below runs.
- **No account, nothing started.** The coordinator's `launch()` only starts observing the account. It reads
  `sync.json`, makes a `SyncClient`, starts timers or touches a file only once the account says signed in.
- **Hooks are optional.** The apps' new hooks (the page observer on `BrowserState`/`Library`, the "local change"
  call after a save) are `nil` closures or weak references when sync is off, so they cost one nil check.
- **Archiving at launch** only waits when the device has an account at launch (`presence.hasAccount`).

## Where the code goes

- New target `SyncWiring` in `Packages/BrowserKit` (depends on `Sync`, `Account`, `BrowserCore`). Shared by both
  apps and unit-tested with fakes (`Tests/SyncWiringTests`):
  - `SyncCoordinator`: owns the `SyncClient`; starts and stops it with the account; status wording; backups;
    navigation sends (`PageSender` + `Debouncer`); history timer; archiving gate; sign-out; Sync Now.
  - `SyncWiringHost`: what an app's state owner provides (snapshot, exclusions, apply now, save now, load remote
    pages).
  - `SyncAccountSource`: the account as the coordinator needs it; `AccountManager` conforms. Tests use a fake.
  - `SyncClientDriving`: the client calls the coordinator makes; `SyncClient` conforms. Tests use a fake.
  - `SyncFiles`, `SyncBackups`: where `sync.json` and `before-sync/` live, and the dated copies.
  - `SyncStatusWording`: plain wording for every client status.
  - iOS only: `BrowserState: SyncWiringHost`, using new public hooks in `BrowserCore`.
- `BrowserCore`: small additive hooks only: `PageActivityObserver` (protocol), `stateLoadFailed`, an immediate
  awaitable save, a "saved" callback, remote-apply helpers for `BrowserState` (memo of what was shown, successors,
  unloading removed tabs, pending remote loads), and the page hooks in `TabSession`.
- Mac app: `Library: SyncWiringHost` (`Mac/Sources/State/Library+Sync.swift`), page hooks in `TabController`,
  successors in `Browser`, the coordinator in `AppDelegate`, quit and wake handling, the Settings pane.
- iOS app: the coordinator in `BrowsaApp`, scene phases, the Settings pane.

## Steps

1. Plan (this file).
2. `SyncWiring` target with the coordinator and its tests.
3. `BrowserCore` hooks and the iOS host; iOS app wiring.
4. Mac host and wiring.
5. Settings panes (status line, Sync Now, sign-out offer to send waiting changes, before-sync footnote) and the
   Mac archive-after picker showing a synced value it doesn't list.
6. Docs: `docs/sync.md` (how it fits together, test script for Josh).
7. Verification: `swift test`, the SyncE2E script, `tools/dev.sh check`, iOS simulator Debug compile, Release
   compiles of both apps with the bundle id overridden.

## Decisions

- **One client per signed-in account.** The coordinator makes the client when the account signs in and drops it
  when the account changes or goes. A different user id reads `sync.json`, sees another account and calls
  `SyncState.switchAccount` (first join against the new account).
- **State that failed to load.** Both apps fall back to a fresh Personal/Work state when `state.json` exists but
  can't be read. They now note that (`stateLoadFailed`); the host then returns nil from `syncSnapshot()` for the
  rest of that run, so sync stops with "can't read this device's tabs" instead of seeing the fallback as real.
  The fallback itself is unchanged. A missing `state.json` (a new install) is a real, empty state.
- **Clear on quit (Mac)** is not sent as a "Clear history" marker: it would wipe every device's history at each
  quit. Only the Settings button is.
- **Remote pages** load at once only on a tab on screen whose page has no focused text field (checked with a small
  script); otherwise the next time the tab is shown.
- **User-started navigation**: every main-frame address change counts, except in a tab that is showing a page
  that came from sync, until the user next navigates there (a click, a form, back or forward, reload, or an
  address typed or picked). Restores send nothing because a page equal to the synced one isn't sent.
- **Mass deletes the user meant** (Clear Archive, Clear History on the Mac, closing many tabs, deleting a Space)
  go through one coordinator function, `localChanged(intendedBulkDelete:)`, ready for the client call being
  added on `claude/sync-client`.
- **Account deleted or deletion pending**: sync stops and the sync state file for that account is cleared through
  one coordinator function (`forgetSyncState`), ready for the client call being added.
