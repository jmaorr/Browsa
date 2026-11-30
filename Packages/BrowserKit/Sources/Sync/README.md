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
    func syncSnapshot() -> BrowserSnapshot? { /* the same snapshot you save as state.json, or nil if unreadable */ }
    func syncApply(_ update: SnapshotUpdate) { /* see below */ }
    var syncExclusions: SyncExclusions { SyncExclusions(spaceIDs: [agentSpaceID], tabIDs: chromiumTabIDs) }
}
```

- `syncSnapshot()` returns the state as it is now. Return nil only if the state can't be read. Never return a
  fresh "Personal" fallback: sync would read that as "the user deleted everything".
- `syncApply(_:)` is how remote changes arrive. Do the following, in this order:
  1. If `update.isFirstJoin`, copy `state.json` and `history.json` into `Browser/before-sync/` first.
  2. If `update.isLargeDelete`, save a dated copy of `state.json` first.
  3. Replace your Spaces, favourites, archive, saved sites and settings with `update.snapshot`, then save as you
     normally do. Sync itself never writes `state.json`.
  4. For each id in `update.report.removedOpenTabIDs` that is on screen, close it and pick the successor with
     `CloseRules`.
  5. For each tab in `update.report.remotePages`: if it's on screen, load the address; otherwise load it the next
     time the tab is shown. Call `PageSender.noteRemotePage(tabID:)` first, so that load isn't sent back.
  6. Repoint what you keep outside the snapshot by `update.remap.spaces`: Space Routing rules, Live Folder owners,
     the Agent Space id.
  7. Show `update.rejections` if you like. For example, `last_space` has a message ready to show.
- `syncExclusions` says what stays on this device:
  - the Agent Space;
  - tabs on the Chromium engine;
  - optionally a wider device-only rule through `isDeviceOnly`.
  
  By default, every address that isn't http(s) or that is on a local host stays here, and so do blank tabs. Live
  Folders, private tabs and per-device fields (selection, open folders, `interactionState`, `windowKey`, local
  certificate errors, profiles) are always left out. You don't list them.

## 2. Making the client

```swift
let client = SyncClient(
    configuration: .init(url: URL(string: "wss://sync.browsa.app/v1/sync")!),
    transport: URLSessionSyncTransport(),
    state: SyncState.load(from: syncFile) ?? SyncState(accountID: clerkUserID),
    host: library,
    history: historyStore,                       // HistoryStore conforms to SyncHistoryHost
    tokenProvider: { try await clerkSessionToken() },
    persist: { state in try? state.save(to: syncFile) },
    log: { Logger.sync.info("\($0)") })
```

- **Tokens.** `tokenProvider` is called for every connection. Ask Clerk for a fresh token each time. Throw
  `SyncClient.SessionLost()` when there is no session any more; sync then stops and keeps the outbox. The token
  only ever travels in the `Authorization` header, and nothing here logs it.
- **The sync state** (`SyncState`) is one JSON file beside `state.json`, for example `Browser/sync.json`. It holds
  the shadow, the outbox, `lastSeq`, the epoch and the history baseline. `persist` is called whenever it changes.
- **Changing account.** If the signed-in user isn't `state.accountID`, call `state.switchAccount(to:)` before
  making the client. That device then first-joins the new account.
- **Status.** Read `client.status`, or iterate `client.statusUpdates`, for Settings › Sync:
  - `.upToDate(pending:)`
  - `.offline(pending:)`
  - `.storageFull(pending:)`: the account hit a storage limit; refused changes stay on this device.
  - `.stopped(reason)`: the reason is `.accountDeleted` (sign out locally), `.unsupportedVersion` (ask the user to
    update), `.sessionLost`, `.forbidden`, `.signedOut` or `.stopped`.

## 3. Running it

- Call `client.start()` when sync is on and the app is active. Call `client.stop()` when iOS goes to the
  background (the outbox is kept). The Mac stays connected.
- After every save of local state, call `client.localChanged()`. Sync compares the snapshot with its shadow and
  sends what changed, so edits don't need to announce themselves.
- Archiving: with sync on, archive stale tabs only once the status is `.upToDate`. The archive move is an ordinary
  change.
- A chosen sign-out: call `client.signOut()`. It clears the outbox; everything on the device stays.

## 4. Navigation sends

A tab's address is sent only when a navigation the user started has settled:

```swift
var pageSender = PageSender()
let settle = Debouncer<UUID>(delay: .milliseconds(1500))

// When the main frame commits:
if userStartedIt { pageSender.userNavigated(tabID: tab.id) }
settle.call(tab.id) {
    guard pageSender.shouldSend(tabID: tab.id, userInitiated: userStartedIt), let url = tab.url else { return }
    Task { await client.sendPage(tabID: tab.id, url: url, title: tab.title) }
}
```

Any new commit restarts the wait. A redirect caused by loading a remote page isn't sent, because
`noteRemotePage` came first.

## 5. History

- Call `client.uploadHistory()` every few minutes and when going to the background. It sends what changed since
  the last upload: visits added, not totals.
- After clearing history locally: `client.clearHistory(at: .now)`.
- After removing one entry: `client.removeHistory(key: URLNormalizer.key(for: url))`.
- History from other devices is merged into the `HistoryStore` by itself. Frecency and the bookmark flag stay
  local.

## Testing

- `swift test --filter SyncTests` runs everything against an in-memory server (`Tests/SyncTests/FakeSyncServer.swift`).
- `Packages/BrowserKit/Tests/SyncE2E/run.sh` runs two real clients against the real server under `wrangler dev`.
  It uses a throwaway signing key and needs `npm ci` in `sync/` first. Nothing is deployed.
