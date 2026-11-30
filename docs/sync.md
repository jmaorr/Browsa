# Browsa Sync in the apps

How the sync client is connected to the Mac and iOS apps, what each app does with an account, and how to try
it. The client itself is `Packages/BrowserKit/Sources/Sync` (its README); the account is `docs/account.md`; the
server is `sync/`. Plan and decisions: `docs/superpowers/plans/2026-12-01-sync-wiring.md`.

## With no account, nothing changes

Sync is off unless this device is signed in. The guards, in order:

1. **No configuration, no coordinator.** Each app makes a `SyncCoordinator` only when `AccountManager.isAvailable`
   (the Info.plist has a usable Clerk key and sync server). Release builds have none, so there is no coordinator,
   no Sync pane or row, and no trace of Sync. (`BrowsaApp.startSync`, `AppDelegate.sync`.)
2. **No account, nothing started.** `SyncCoordinator.launch()` only watches the account. It reads or writes no
   file, makes no client, runs no timer and opens no connection until the account is signed in
   (`SyncCoordinator.reconcile`). Tested in `noAccountTouchesNothing`.
3. **The apps' hooks are nil.** The state owners' sync hooks (`BrowserState.onSaved`, `pageObserver`,
   `onIntendedBulkRemoval`; the Mac's `Library.syncCoordinator`) are set only while a client runs
   (`syncAttach`). `pendingRemoteLoads` stays empty. Each hook is one nil or empty check.
4. **Archiving at launch** only waits on the Mac when it was signed in at launch (`syncAtLaunch`); on iOS,
   `whenCaughtUp` runs the archive at once when sync isn't running.
5. **A `state.json` that fails to load** still gives the same fresh fallback state as before. The one addition,
   for everyone: a dated copy of the unreadable file (`state-unreadable-<date>.json`) and a small marker
   (`state-load-failed.json`) are written beside it before any save can overwrite it (`StateFileRecovery`). Only
   sync reads the marker and the in-memory flag (`stateLoadFailed`).

## How it fits together

- `SyncWiring` (new target in `Packages/BrowserKit`), shared by both apps:
  - `SyncCoordinator`: one per app (the Mac has one however many windows). Owns the `SyncClient`. Starts it while
    signed in; stops it (keeping the outbox) when the session is lost; signs the client out (dropping the outbox)
    on a chosen sign-out; stops it and forgets `sync.json` when the account's deletion is pending or the account
    is deleted (here or on another device). A different account signing in gets a new client and a fresh sync
    state, so it first-joins that account (`SyncState.switchAccount`).
  - `SyncWiringHost`: what the state owner provides. `BrowserState` (iOS, in `SyncWiring`) and `Library` (Mac,
    `Mac/Sources/State/Library+Sync.swift`) conform.
  - `SyncAccountSource` (`AccountManager` conforms) and `SyncClientDriving` (`SyncClient` conforms): seams for the
    tests' fakes.
  - `SyncFiles`: `sync.json`, `before-sync/` and the dated copies. `SyncStatusWording`: the status line.
- Files, all in the app's `Browser` folder beside `state.json` (Mac: `~/Library/Application Support/<bundle
  id>/Browser`; iOS: the app's Application Support):
  - `sync.json`: the client's state. Written only by the client, after the app has saved `state.json`.
  - `before-sync/state-before-first-join-<date>.json` and `history-before-first-join-<date>.json`: copies made
    just before a first join changes anything.
  - `before-sync/state-before-large-delete-<date>.json`: a copy made before applying more than 20 deletes from
    another device.
  - `sync-unreadable-<date>.json`: a `sync.json` that couldn't be read, kept before starting afresh (a first join
    against the account, which matches by id before name and keeps the account's deletes).
  - `state-unreadable-<date>.json` and `state-load-failed.json`: a `state.json` that couldn't be read, and the
    marker that sync must join afresh (below). Written with or without an account.

## What each app does with an account

- **Changes made here** are found by comparing the saved state with sync's shadow, after each save of
  `state.json` (`localStateSaved` from the save path, not from each edit). Clear Archive, Clear Tabs, Close Other
  Tabs, deleting a Space and the Mac's Clear History mark the next save as a deliberate mass delete
  (`userRemovesManyAtOnce`), so the client's tripwire doesn't undo them.
- **Changes from other devices** are applied in place, at once, then `state.json` is saved before the client
  saves its own state. Before applying: copies on a first join or a large delete. After: a tab on screen that was
  deleted, archived or moved away gives way to the next one by the shared close rule (per window on the Mac);
  pages of tabs that went are unloaded; on the Mac a window on a deleted Space moves off it and a tab now in a
  Space with another profile gets a new page; Space ids that changed in a first join are followed by the current
  Space, Space Routing, the Agent Space id, the Pull Requests folders' organisations and the outside-links Space.
- **What stays on the device**: the Private Space, the Mac's Agent Space and Chromium-engine tabs, Live Folders,
  and device-only addresses (the client's default rule).
- **Navigation**: when a tab's address changes (a commit or the page's own history change) and stays put for
  1.5 seconds, it is sent; redirects and history churn inside that wait collapse to the last address. A tab
  showing an address that came from another device sends nothing until the user navigates there (a click, a
  form, back or forward, reload, or a typed or picked address).
- **Addresses from other devices**: a tab with no live page loads the new address when it is next shown. A live
  page on screen follows at once unless someone is typing (Browsa's own field, or a focused field on the page);
  otherwise it follows when the tab is next shown (on iOS also on coming back to the foreground). Meanwhile its
  old page doesn't save its back and forward list over the cleared one or put its old address back.
- **Archiving** waits, with an account, until sync has caught up, and then works from the synced last-active
  times. If sync stops instead (session lost, say), archiving runs as before.
- **History** is uploaded every five minutes while connected, and on going to the background (iOS) or quitting
  (Mac). Settings › Clear History also clears the other devices' history. The Mac's "clear history when Browsa
  quits" does not: it would wipe every device's history at each quit. `SyncCoordinator.historyEntryRemoved(url:)`
  is ready for removing one entry; neither app has that command yet.
- **iOS**: going to the background saves, sends settled pages, uploads history and disconnects (the client sends
  last-active times first), with a background task for time. Coming back reconnects and catches up.
- **Mac**: stays connected; waking from sleep or a network change reconnects at once (otherwise the client's own
  backoff, at most a minute). Those two watchers are set up whenever a client starts and taken down when it stops.
  Quitting stops the client and waits for it (it saves at once), after sending what's waiting if it's running;
  bounded at four seconds together with clearing on quit.
- **A `state.json` that failed to load**: in that run the host gives sync no snapshot, so sync stops with "Can't
  sync: this device's tabs couldn't be read" and changes nothing. While the marker is there (later runs too, after
  the fallback has been saved over the bad file), a signed-in device starts sync from an empty sync state: a first
  join, which keeps everything on both sides, deletes nothing and makes the `before-sync` copies. The marker goes
  once that join has completed (the client is caught up).
- **Settings › Sync**: the status line in plain words ("Up to date", "Syncing…", "Offline, 3 changes waiting",
  storage full, can't sync and why), Sync Now, a footnote about `before-sync` after a first join, and on Sign Out,
  when changes are waiting and the client is connected, "Send Changes, Then Sign Out" or "Sign Out Now".
- **Archive-after**: a value the Mac's list doesn't offer (6 hours or Never, set on an iPhone) shows as it is
  in the Mac's picker and isn't changed.

## Test script (Browsa Dev and a second device)

Nothing here can be checked without signing in for real. Use Browsa Dev on the Mac (`tools/dev.sh sync`) and the
iOS app's Debug build on a simulator or phone, whichever Josh allows; both talk to the staging server.

1. **Before signing in**: open Settings › Sync. Note the `Browser` folder's contents; there must be no
   `sync.json` and no `before-sync` folder, and nothing should change while you browse.
2. **Sign in on the Mac** (Settings › Sync › Sign In). The status should go "Connecting…", "Syncing…", then "Up to
   date". The account starts from this Mac (an empty account takes this Mac's data). `sync.json` appears.
3. **Sign in on the second device with the same address.** This is a first join: look for
   `Browser/before-sync/state-before-first-join-…json` and `history-before-first-join-…json` on that device, and
   the footnote in its Settings › Sync. Spaces with the same name merge; nothing is lost on either side.
4. **Try**, watching the other device:
   - rename a Space, change its colour, add one, reorder;
   - open a tab, navigate in it (the address should arrive about 1.5 seconds after it settles), pin it, move it
     to another Space, close it while the other device shows it (that device should show the next tab);
   - add and reorder favourites; change a synced setting (search engine, archive-after: set 6 hours on iOS and
     check the Mac's picker shows "6 hours" without changing it);
   - Clear Archive with many archived tabs (it should go through, not show "Can't sync");
   - visit pages, wait five minutes (or background the iPhone / quit the Mac), and check they show in the other
     device's suggestions; Clear History in Settings and check the other device's history clears.
5. **Offline**: turn the network off, make changes; the status should say "Offline, N changes waiting". Turn it on
   (on the Mac, it should reconnect at once); the changes go.
6. **iOS background**: send the app to the background, change things on the Mac, come back: it catches up. A tab
   navigated just before backgrounding should still arrive on the Mac.
7. **Typing**: on the Mac, focus a text field on a page; on the other device, navigate that tab. The Mac's page
   should not move until you next show that tab.
8. **Sign out** with changes waiting and online: the dialog offers "Send Changes, Then Sign Out". Everything stays
   on the device; `sync.json` stays (signing back in to the same account rejoins by id).
9. **Account switch**: sign in with another address. Its first join runs (a new before-sync copy).
10. **Delete Account** from one device: the other should stop with "This account was deleted", sign out by itself,
    and its `sync.json` should be gone.

**Where the backups are**: `Browser/before-sync/` beside `state.json`. To undo a first join by hand: quit the app,
sign out first if needed, and copy `state-before-first-join-….json` over `state.json` (and the history copy over
`history.json`).

**Turning it off**: Settings › Sync › Sign Out. Sync stops at once and nothing more is sent; everything on the
device stays. To remove all trace, also delete `sync.json` and `before-sync` by hand.

## Decisions for Josh

- **Clearing history when the Mac quits is not sent to other devices.** The Settings button "Clear History" is:
  every device clears its history up to that moment. The "clear history and website data when Browsa quits"
  preference is this Mac's own habit; sending it would wipe every device's history at each quit. The archive it
  empties is still a deliberate bulk delete, so it syncs as one. Say if you want quit-clearing to reach the other
  devices.
- **After a failed load, a first join rather than a rejoin.** A rejoin compares the state with what sync last
  knew, which for a fallback state reads as "everything deleted". A first join deletes nothing on either side;
  the cost is that the device's Spaces are matched by name again and its tabs added, which may duplicate. The
  marker keeps this up until a join completes, across launches.

## Known limits

- Removing one history entry has no command in either app yet.
- The Mac's "clear on quit" runs before sync's last send at quit, so history visited in that session was already
  uploaded on the five-minute timer and stays in the account.
