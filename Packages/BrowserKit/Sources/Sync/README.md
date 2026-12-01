# Sync: wiring Browsa Sync into an app

This target is the client for Browsa Sync. It holds every sync rule, but no UI, no Clerk and no app code. The
server and its wire protocol are in `sync/` (`sync/PROTOCOL.md`). The design is
`docs/superpowers/specs/2026-11-30-sync-design.md` plus the client revisions, and the build plan is
`docs/superpowers/plans/2026-11-30-sync-client-core.md`.

The app has five jobs: provide a host, a token provider, somewhere to save the sync state, navigation sends, and
history. `SyncClient` does the rest.

## 1. The host: the app's state owner

Make the object that owns the browser state conform to `SyncHost`. That is `BrowserState` on iOS and `Library` on
the Mac. It works on the main actor:

```swift
extension Library: SyncHost {
    func syncSnapshot() -> BrowserSnapshot? { /* the snapshot you save as state.json; nil if it couldn't be read */ }

    func syncApply(_ update: SnapshotUpdate) async {
        // 1. Synchronously, before any await: an await first would let a user edit slip in between the
        //    snapshot being read and being applied.
        let result = update.apply(to: &spaces, archive: &archive, favorites: &favorites, saved: &saved, settings: &settings)
        handle(result, update)              // also synchronous: the list below
        // 2. Then save state.json durably, and only then return.
        await saveNow()
    }

    var syncExclusions: SyncExclusions { SyncExclusions(spaceIDs: [agentSpaceID], tabIDs: chromiumTabIDs) }
}
```

**Save before returning.** The client saves its own state (the shadow and `lastSeq`) only after `syncApply` has
returned, so the order on disk is always the app's state first and sync's second.
- In that order, a crash between the two saves is harmless: at the next start sync finds changes that the server
  answers "unchanged".
- The other order would make this device delete, for everyone, what another device had just made.

Don't use the usual one-second delayed save here.

**`syncSnapshot()`** returns the state as it is now. Return nil if the state can't be read. Never return a fresh
"Personal" fallback state. Sync refuses a mass delete anyway: more than 20 deletes and more than half of
everything, or every Space at once. In that case it sends nothing, shows `.cannotSync(.tooManyDeletes)` and fetches
the account again to put the state right. But don't rely on that.

**`syncApply(_:)`**, step by step:
1. If `update.isFirstJoin`, first copy `state.json` and `history.json` into `Browser/before-sync/`. If
   `update.isLargeDelete`, first save a dated copy of `state.json`.
2. Call `update.apply(to:archive:favorites:saved:settings:)`. This is `SnapshotMerge.apply` in `BrowserCore`. It
   updates the live `Space` and `BrowserTab` objects in place, by id. Every object that still exists keeps its
   identity, so web views, Mac tab controllers, per-window selection and splits stay attached. It writes only
   synced fields:
   - It never touches `windowKey`, `openerID`, selection, the sidebar, profiles, loading, call or media state.
   - It never copies `interactionState` back from the snapshot. The only thing it does to `interactionState` is
     clear it for a tab whose address came from another device.
   - It never touches the Private Space.
   - It copies only the synced settings.
3. Act on the result. This is everything the host must do with it:

   | Result field | What to do |
   |---|---|
   | `removedOpenTabIDs` | If one is on screen, close it and pick the successor with `CloseRules`. Unload its page either way. |
   | the rest of `removedTabIDs` | Unload their pages (archived or deleted tabs that weren't open in a Space). |
   | `removedSpaceIDs` | Mac: move every window showing that Space off it (`leaveSpace`). iOS: if it was `selectedSpaceID`, pick another. |
   | `movedTabIDs` | Mac: reload a tab whose Space now uses another profile (`reloadIfProfileChanged`). |
   | `remotePageTabIDs` | See the next point. |
   | `addedTabIDs`, `addedSpaceIDs` | Nothing needed; they load when shown. |

   In detail:
   - For each tab in `result.removedOpenTabIDs` that is on screen, close it and pick the successor with
     `CloseRules`.
   - For each tab in `result.remotePageTabIDs` (or `update.report.remotePages`): if it's on screen, load the
     address; otherwise load it the next time the tab is shown. Call `PageSender.noteRemotePage(tabID:)` first,
     so that load isn't sent back.
   - Repoint what you keep outside the snapshot by `update.remap.spaces`: Space Routing rules, Live Folder owners,
     the Agent Space id.
   - Show `update.rejections` if you like.
4. Save `state.json`, then return.

**`syncExclusions`** says what stays on this device:
- the Agent Space;
- tabs on the Chromium engine;
- optionally a wider device-only rule through `isDeviceOnly`.

By default, every address that isn't http(s) or that is on a local host stays here, and so do blank tabs. Live
Folders, private tabs and per-device fields are always left out. You don't list them.

## 2. Making the client

```swift
let state: SyncState
switch SyncState.read(from: syncFile) {
case .loaded(let s) where s.accountID == clerkUserID: state = s
case .loaded: state = SyncState(accountID: clerkUserID)            // another account: start afresh
case .missing: state = SyncState(accountID: clerkUserID)
case .unreadable(let data):
    try? data.write(to: syncFile.appendingPathExtension("unreadable-\(Date.now.timeIntervalSince1970)"))
    state = SyncState(accountID: clerkUserID)
}
let client = SyncClient(
    configuration: .init(url: URL(string: "wss://sync.browsa.app/v1/sync")!),
    transport: URLSessionSyncTransport(),
    state: state,
    host: library,
    history: historyStore,                       // HistoryStore conforms to SyncHistoryHost
    tokenProvider: { try await clerkSessionToken() },
    persist: { state in try? state.save(to: syncFile) },
    log: { Logger.sync.info("\($0)") })
```

- **Starting afresh** (no `sync.json`, or an unreadable one) means a first join. It is careful:
  - records with the same id as the account's are the same records, even if renamed elsewhere;
  - anything the account holds as deleted is dropped here, not uploaded again;
  - only then are Spaces matched by name.
- **Tokens.** `tokenProvider` is called for every connection. Throw `SyncClient.SessionLost()` when the session is
  gone; sync then stops and keeps the outbox. The token only travels in the `Authorization` header, redirects are
  refused, and nothing logs it.
- **Saving the sync state.** `persist` gets the state to save. Saves are gathered up (`Configuration.saveDelay`)
  because the shadow can be large. They always come after the app's own save of what they reflect.
- **Status.** Read `client.status`, or iterate `client.statusUpdates`, for Settings › Sync:

  | Status | Meaning |
  |---|---|
  | `.upToDate(pending:)` | Connected and caught up. |
  | `.offline(pending:)` | Not connected; retrying. |
  | `.storageFull(pending:)` | The account hit a storage limit; refused changes stay on this device. |
  | `.cannotSync(.tooManyDeletes(n))` | A mass delete was refused and is being put right. |
  | `.cannotSync(.seedTooLarge)` | The server refused the seed; not resent until it changes. |
  | `.stopped(.accountDeleted)` | Sign out locally. |
  | `.stopped(.unsupportedVersion)` | Ask the user to update. |
  | `.stopped(.stateUnreadable)` | The app's state couldn't be read when changes arrived; nothing was applied. Call `start()` again when it can be read. |
  | `.stopped(.sessionLost)`, `.stopped(.forbidden)`, `.stopped(.signedOut)`, `.stopped(.stopped)` | As named. |

## 3. Running it

- Call `client.start()` when sync is on and the app is active. Call `client.stop()` when iOS goes to the
  background: it sends tabs' last-active times first (otherwise they go at most once a minute per tab), and keeps
  the outbox. The Mac stays connected.
- After every save of local state, call `client.localChanged()`. Sync compares the snapshot with its shadow and
  sends what changed, so edits don't need to announce themselves.
- After a bulk delete the user asked for, call `client.localChanged(intendedBulkDelete: true)` instead: Clear
  Archive, Clear History (which on the Mac also empties the archive), Clear Tabs, Close Other Tabs. The first look
  for changes after the client is made refuses more than 20 deletes that are more than half of everything, as a
  guard against a wrong state loaded from disk. Without this call, a bulk delete made in that first moment would be
  undone. Deleting every Space at once is always refused.
- If the app reloads its state from disk while running, call `client.stateReloaded()` so the next look is guarded
  again.
- **Quitting.** Sync's own saves are gathered up for half a second. When the Mac app terminates, call
  `client.stop()` (and wait for it), which saves at once; iOS does the same on going to the background.
- Archiving: with sync on, archive stale tabs only once the status is `.upToDate`. The archive move is an ordinary
  change.
- A chosen sign-out: call `client.signOut()`. It clears the outbox; everything on the device stays.
- **The account was deleted** (or its deletion is pending): call `client.forgetAccount()`, which stops sync and
  saves an empty state, and/or `SyncState.forget(at: syncFile)` to remove the file. Nothing kept for that
  account (shadow, outbox, pending pages) may be used again. Do the same when the status becomes
  `.stopped(.accountDeleted)`.

## 4. Navigation sends

A tab's address is sent only when a navigation the user started has settled:

```swift
var pageSender = PageSender()
let settle = Debouncer<UUID>(delay: .milliseconds(1500))

// When the main frame commits:
if userStartedIt {
    pageSender.userNavigated(tabID: tab.id)
    Task { await client.notePendingPage(tabID: tab.id, url: url, title: tab.title) }   // saved, in case the app quits
}
settle.call(tab.id) {
    guard pageSender.shouldSend(tabID: tab.id, userInitiated: userStartedIt), let url = tab.url else { return }
    Task { await client.sendPage(tabID: tab.id, url: url, title: tab.title) }
}
```

- Any new commit restarts the wait.
- A redirect caused by loading a remote page isn't sent, because `noteRemotePage` came first.
- A page noted but never sent (the app quit within the wait) is sent at the next start, if the tab is still at
  that address.

## 5. History

- Call `client.uploadHistory()` every few minutes and when going to the background. It sends what changed since
  the last upload: visits added, not totals.
- After clearing history locally: `client.clearHistory(at: .now)`.
- After removing one entry: `client.removeHistory(key: URLNormalizer.key(for: url))`.
- History from other devices is merged into the `HistoryStore` by itself. Frecency and the bookmark flag stay
  local.

Known limit: after `sync.json` is lost, or after switching account and back, the device doesn't know what it
uploaded before. Its local visit counts, which already include the server's, are then added once more. Only
suggestion ranking is skewed.

## Still to check against staging

- That a real 403 or 410 at the handshake shows up as a status through `URLSessionWebSocketTask` on iOS and macOS.
  When it doesn't, the transport repeats the request as plain HTTP to read the status (tested against the local
  server, whose statuses come through anyway).
- The `azp` of the clerk-ios SDK's tokens, for the server's authorised parties (see `sync/README.md`).

## Testing

- `swift test --filter SyncTests` runs everything against an in-memory server (`Tests/SyncTests/FakeSyncServer.swift`).
- `Packages/BrowserKit/Tests/SyncE2E/run.sh` runs real clients against the real server under `wrangler dev`, plus
  a second server with lowered limits (`TEST_LIMITS`). It uses a throwaway signing key and needs `npm ci` in
  `sync/` first. Nothing is deployed.
