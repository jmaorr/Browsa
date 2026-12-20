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
  Space, Space Routing, the Agent Space id, the Pull Requests folders' organisations, the outside-links Space and
  each Mac window's panels. `state.json` is then saved without asking pages for their back and forward lists
  (they didn't change); if that save fails, the client keeps nothing of the change and stops with "Can't sync:
  Browsa couldn't save this device's tabs" (`SyncHost.syncApplyAndSave`, `.stopped(.saveFailed)`).
- **A tab in a call** (Mac) that another device closes or archives is not closed here: it goes back into its
  Space's Today list, its page and the call go on, and a toast says nothing was lost. From then on that tab stays
  on this Mac only (it is excluded from sync) until the user closes it. iOS has no call state, so nothing to do.
- **What stays on the device**: the Private Space, the Mac's Agent Space and Chromium-engine tabs, Live Folders,
  and device-only addresses (the client's default rule).
- **Navigation**: when a tab's address changes (a commit or the page's own history change) and stays put for
  1.5 seconds, it is sent; redirects and history churn inside that wait collapse to the last address. A tab
  showing an address that came from another device sends nothing until the user takes it over: a navigation they
  start (a click on a link, a form, back or forward, reload, a typed or picked address), or, once the remote
  page has finished loading (that load, not the old page finishing while the new address waits), any click, tap
  or key press on the page (so sites that move with the history API are
  sent again). One tab's address is sent at most once every five seconds (its latest address).
- **Addresses from other devices**: a tab with no live page takes the new address at once and its page loads it
  when it is next shown. A tab with a live page keeps describing the page in front of the user (address bar and
  title): the new address waits in `pendingRemoteLoads` (and is what `state.json` saves for it) until the page
  loads it, and the tab takes it as that load starts. The page follows at once if it is on screen and nobody is
  typing (Browsa's own field, or a focused field on the page, checked in Browsa's own content world); otherwise
  when the tab is next shown (on iOS also on coming back to the foreground). While that load is starting, the old
  page's back and forward list isn't saved for the tab (`RemoteLoadsInFlight`), so a restart can't bring the old
  page back.
- **Archiving** waits, with an account, until sync is caught up, and then works from the synced last-active
  times. Each later run of the archive (the Mac's half-hourly one, iOS coming to the foreground) waits again
  until sync is caught up at that moment. So a device that stays offline archives nothing until it next connects
  (a laptop used offline for a week keeps its Today tabs for that week); that is by design, so a device never
  archives a tab that is in use elsewhere. If sync stops instead (session lost, say), archiving runs as before.
  The archive never takes a Space's most recently used tab (`ArchiveRules.staleTabs`), with or without an
  account: which tab is selected or on screen is known only to its own device, so without this an iPhone archived
  the tab a Mac was keeping as a Space's selected one (seen in the 1 Dec 2026 trial).
- **History** is uploaded every five minutes while connected, and on going to the background (iOS) or quitting
  (Mac). Settings › Clear History also clears the other devices' history and empties the shared archive. The
  Mac's "clear history when Browsa quits", with sync running, clears this Mac's local history only and leaves the
  shared archive alone (`HistoryClearing`); without sync it does exactly what it did before. `SyncCoordinator.historyEntryRemoved(url:)`
  is ready for removing one entry; neither app has that command yet.
- **iOS**: going to the background saves, sends settled pages, uploads history and disconnects (the client sends
  last-active times first), with a background task for time. Coming back reconnects and catches up.
- **Mac**: stays connected; waking from sleep or a network change reconnects at once (otherwise the client's own
  backoff, at most a minute). Those two watchers are set up whenever a client starts and taken down when it stops.
  Quitting stops the client and waits for it (it saves at once), after sending what's waiting if it's running;
  bounded at four seconds together with clearing on quit.
- **A `state.json` that failed to load**: the app writes the dated copy and the marker as it loads. While the
  marker is there (that run, and later runs after the fallback has been saved over the bad file), a signed-in
  device starts sync from an empty sync state: a first join, in the same run, which keeps everything on both
  sides, deletes nothing and makes the `before-sync` copies. The marker goes once that join has completed (the
  client is caught up). In the run where the load failed, every client started (another account signing in
  later in that run, say) starts afresh the same way, marker or not.
- **Settings › Sync**: the status line in plain words ("Up to date", "Syncing…", "Offline, 3 changes waiting",
  storage full, can't sync and why), Sync Now, a footnote about `before-sync` after a first join, and on Sign Out,
  when changes are waiting and the client is connected, "Send Changes, Then Sign Out" or "Sign Out Now".
- **Archive-after**: both apps offer the same seven choices (`ArchiveRules.periods`), so a synced choice is
  always one either could have made. A value outside the list (from an older or later build) shows as it is in
  the Mac's picker and isn't changed.

## Test script (Browsa Dev and a second device)

**Before Josh signs in with his real tabs**, all of these must be true (from the wiring's re-check):

- [ ] A copy of Browsa Dev's whole `Browser` folder has been taken by hand first.
- [ ] This script has been run end to end with a throwaway account on a copy of his state (a second macOS user or
      a copied profile): a second device, sign-out, Delete Account, and one restore from the `before-sync` copy.
- [ ] In that trial, on a real page: clicks, text selection, scrolling, double-tap zoom and long-press still work
      on iOS with sync's tap watcher on, and typing in a page on the Mac is unaffected by sync's event monitor.
- [ ] In that trial, with a page open on both devices: navigate on one and confirm the other's address bar never
      shows the new address above the old page.
- [ ] He knows Browsa Dev and the iOS Debug build sync to the production server with his real account (since
      20 Dec 2026, see `docs/account.md`), and that the server can read addresses, titles and history.

Nothing here can be checked without signing in for real. Use Browsa Dev on the Mac (`tools/dev.sh sync`) and the
iOS app's Debug build on a simulator or phone, whichever Josh allows; both talk to the production server unless
the branch puts the staging pair back (`docs/account.md`).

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
     device's suggestions; Clear History in Settings and check the other device's history clears;
   - with "clear history when Browsa quits" on and some archived tabs, quit the Mac: the other device's archive
     must be unchanged;
   - on the Mac, join a call (Meet) in a tab; on the other device, close that tab: the call must go on, with a
     toast saying nothing was lost;
   - on the other device, open a single-page site (YouTube) in a tab; on the Mac, show that tab, click in the
     page and move around the site: the other device should follow.
5. **Offline**: turn the network off, make changes; the status should say "Offline, N changes waiting". Turn it on
   (on the Mac, it should reconnect at once); the changes go.
6. **iOS background**: send the app to the background, change things on the Mac, come back: it catches up. A tab
   navigated just before backgrounding should still arrive on the Mac.
7. **Typing**: on the Mac, focus a text field on a page; on the other device, navigate that tab. The Mac's page
   should not move until you next show that tab, and until then its address bar must still show the page that is
   there (not the new address).
8. **Sign out** with changes waiting and online: the dialog offers "Send Changes, Then Sign Out". Everything stays
   on the device; `sync.json` stays (signing back in to the same account rejoins by id).
9. **Account switch**: sign in with another address. Its first join runs (a new before-sync copy).
10. **Delete Account** from one device: the other should stop with "This account was deleted", sign out by itself,
    and its `sync.json` should be gone.

**Where the backups are**: `Browser/before-sync/` beside `state.json`. To undo a first join by hand: quit the app,
sign out first if needed, copy `state-before-first-join-….json` over `state.json` (and the history copy over
`history.json`), and move `sync.json` out of the folder. Leaving `sync.json` there matters: it records what this
device last shared, so signing in to the same account again would compare the restored tabs with it: the tabs
the restore took away would be sent as deletes to the other devices, or, when there are many, the change would
be refused as a mass delete and the account's tabs brought straight back. Without it the next sign-in is a first
join, which merges and deletes nothing. The account's copy on the server and the other devices are not changed by any of this. Checked
by hand on 1 Dec 2026 with Browsa Dev: its tabs, favourites and archive came back as they were.

**Turning it off**: Settings › Sync › Sign Out. Sync stops at once and nothing more is sent; everything on the
device stays. To remove all trace, also delete `sync.json` and `before-sync` by hand.

## Decided by Josh, 2 Dec 2026

- **The Mac's archive picker has the iPhone's seven choices**, 6 hours and Never included.
- **Favourites stop at 20** (`FavoriteRules.limit`), on both apps and with or without an account. Adding a
  twenty-first shows a message instead. The limit is on adding: a first sync that merges two devices' favourites
  can leave more than 20, which are all kept and shown, and importing bookmarks from another browser stops
  adding at 20.
- **Clerk's iOS SDK stays fixed at 1.7.3.** Moving to a newer version is a deliberate change.
- **"Clear history when Browsa quits" stays on this Mac** (first item below).
- **Live Folders don't sync in the first version.** They stay on the Mac.
- **Archiving never takes a Space's most recently used tab, for everyone**, signed in or not.
- **The privacy page** needs a Sync section before release: a draft is in `docs/privacy-sync-draft.md`.

## Decisions for Josh

- **Clearing history when the Mac quits stays on this Mac.** The Settings button "Clear History" is the user
  clearing everywhere: every device clears its history up to that moment and the shared archive empties. The
  "clear history and website data when Browsa quits" preference is this Mac's own habit, so with sync running it
  clears this Mac's local history only, sends no marker and leaves the shared archive alone (not emptied, no
  deletes captured). Without sync it does exactly what it did before. Note that history from other devices (and
  this Mac's earlier uploads) comes back into the local history at the next launch.
- **A tab in a call that another device closes stays open here**, on this Mac only, rather than ending the call.
  It is kept out of sync only for that run (`tabsKeptForCalls` is in memory). After a relaunch it is an ordinary
  Today tab again and is uploaded as a new tab, so it reappears on the device that closed it; probably what the
  user wants once the call is over, and nothing is lost either way.
- **After a failed load, a first join rather than a rejoin.** A rejoin compares the state with what sync last
  knew, which for a fallback state reads as "everything deleted". A first join deletes nothing on either side;
  the cost is that the device's Spaces are matched by name again and its tabs added, which may duplicate. The
  marker keeps this up until a join completes, across launches.

## Known limits

- Removing one history entry has no command in either app yet.
- The Mac's "clear on quit" runs before sync's last send at quit, so history visited in that session was already
  uploaded on the five-minute timer and stays in the account.
- iOS watches for taps on a page (to let a tab that came from another device send again) only on pages made or
  open while sync runs; the watcher never delays or cancels the page's own touches.
