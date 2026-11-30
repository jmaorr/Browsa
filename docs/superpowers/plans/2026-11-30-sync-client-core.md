# Sync client core: plan

Date: 30 November 2026. Branch `claude/sync-client`.
Implements the client half of `docs/superpowers/specs/2026-11-30-sync-design.md` (with its "Revisions after
co-review"), `docs/superpowers/specs/2026-11-30-sync-client-revisions.md` (these win over the design), and the wire
protocol in `sync/PROTOCOL.md`. Pure Swift in a new `Sync` target of `Packages/BrowserKit`, tested in `SyncTests`.
No UI, no Clerk, no app wiring: the Mac and iOS apps plug in later.

## Shape

The work splits into a pure core, which holds every rule and is tested on plain values, and a thin connection
layer that drives it.

```
BrowserSnapshot ──RecordMapper──▶ local records ──SyncDiff(base)──▶ changes ──▶ Outbox ──▶ SyncClient ──▶ server
      ▲                                                                                      │
      └──────────── SnapshotBuilder (rebuild from shadow ⊕ outbox) ◀── Shadow ◀── records ◀──┘
```

- **Records** (`SyncRecord`, `JSONValue`, `RecordKey`): a record is a kind, an id and a JSON body, as on the wire.
- **RecordMapper**: snapshot to records. Spaces, tabs (pinned, Today, archive), folders, favourites, saved sites
  and synced settings. Leaves out everything excluded (Space ids passed in, device-only addresses through a
  predicate the app can extend, Live Folders and their tabs, per-device fields). Positions are fractional keys
  (`Position`, a port of the `fractional-indexing` package); the mapper keeps the positions the base already has
  wherever the order still agrees (longest increasing run) and makes new keys only for items that moved, so a
  move changes one record. Fields it doesn't know (from a newer app) are carried over from the base body.
- **Shadow**: the records as the server last acknowledged them, with their `seq`. Saved beside `state.json`.
- **SyncDiff**: `diff(base, current)`, where base is the shadow with the outbox laid over it. Creates carry the
  whole body; edits carry only changed fields; `page` is never diffed (it is sent by explicit navigation calls);
  records that are present locally but excluded are "frozen" and never deleted. A missing shadow or snapshot
  returns "rejoin needed", never deletes.
- **SnapshotBuilder**: rebuilds the synced parts of a snapshot from the desired records (shadow ⊕ outbox),
  keeping everything per-device and everything excluded where it was. Applying remote records, acks, rejections
  and repairs is always "update the shadow, then rebuild", so corrections fall out and nothing echoes. A remote
  `page` is applied only when the incoming records change it (and clears `interactionState`). Records that can't
  be placed yet (their Space or folder hasn't arrived) are held back, not deleted. Afterwards: the lower tab id
  keeps a favourite two tabs in one Space name, and there is always an ordinary Space
  (`SpaceRules.ensureRegularSpace`). Reports removed open tabs, applied pages, and large deletes.
- **Outbox**: persisted, ordered changes with client change ids and `baseSeq`. Acked changes leave it and their
  records go into the shadow; rejected ones leave it and the rebuild undoes them; a rejected record the server
  doesn't have is remembered as refused and not sent again.
- **Join**: first join (match Spaces by name, account wins attributes and order, local tabs after the account's,
  favourites by address with `favoriteID` repointed, archive union newest first to 500, account settings win,
  id remap table), seed for an empty account (and first join instead on `not_empty`), and rejoin with a shadow
  (by id; drop what the server no longer has that the shadow says was synced; upload what was never synced).
- **History**: delta batches from `HistoryStore` rows against what was last uploaded, clear and remove markers,
  applying server rows and markers. `HistoryStore` gains a small read and merge API in `BrowserCore`.
- **SyncEngine**: the persisted client state (account, epoch, lastSeq, shadow, outbox, history baseline, refused
  records) and the operations on it, all pure.
- **SyncClient** (actor): the socket over an injected `SyncTransport` (in-memory fake in tests; the real one wraps
  `URLSessionWebSocketTask`). hello, welcome, pages, pull, push, ack, changes, resync, seed, ping, close codes
  4001 / 4003 / 4400, a token provider called for every connection, the token only in the `Authorization`
  header, backoff with jitter reset only by `welcome`, no token logging. Talks to the app through a main-actor
  `SyncHost` protocol.
- **Navigation**: `PageSender` turns a settled user-started navigation into a `page` change, and ignores loads
  caused by a remote page; `Debouncer` with an injectable clock for the app's 1.5 second settle.

## Decisions made here

- The archive is one list on every device, so archived tabs use the reserved Space id `archive` in their
  `place`. The server accepts a Space it hasn't seen; deleting a real Space then never takes the archive with it.
- A tab with no address (a blank new tab) counts as device-only until it navigates.
- Remote changes to a frozen tab (now at a device-only address here) are not applied to it.
- A refused record (for example too large) is not sent again until its local copy changes.

## Changes from review during the build (these override the revisions file)

- Reopened closed tabs keep their id. Any record not in the base (new, or deleted by the shadow or the server
  and now back) is sent as a create: the whole body with `create: true`, which the server revives. Every new
  record is sent this way, because the server is being changed to refuse a plain `set` for an id it has never
  seen.
- Every `resync` is a rejoin by id (drop what the shadow says was synced and the server no longer has, with its
  outbox entries; upload what never synced). Only a device with no shadow at all runs first join by name.
- Acks and broadcasts may arrive in several chunks, in order: each chunk is handled on its own.
- A device joining for the first time doesn't apply the account's existing `clear-history` markers to local
  history it has never uploaded.
- A tab naming a favourite this device doesn't have is shown as an ordinary tab, and that isn't sent as an edit.

## After the final protocol (second round)

- Acks and `changes` arrive in parts; one push is in flight at a time, and the next goes after the last part of
  its ack. A push stays within 500 changes, about 1 MB and a rate cost of 2,000. After `rate_limited` the same
  push is sent again once `retryAfterMs` has passed.
- After `unknown_record` the change is dropped and the record is forgotten in the shadow. If this device still
  has the record, it goes up as a create.
- After `quota`, `too_large` or `invalid`, the record stays on this device as it is and isn't sent again until it
  changes; a `quota` refusal also gives the status `storageFull`. After `last_space` or `loop`, the server's copy
  wins.
- Settings never carry secrets: the search engine syncs by name, and a Brave key stays on the device. Archive-after
  syncs as a number of hours, or `"never"`.
- A Space made only because a rebuild left none is "provisional": it isn't sent while catching up. Once live, it
  is sent only if it is still needed or something was put in it.
- Archive: the reserved Space id `archive` works against the final server, but only because the server accepts a
  `place` naming a Space it has never seen, and nothing stops a client creating a Space with that id. The
  suggested server change, to reserve the id in the protocol, is in the client report.
- `Sources/Sync/README.md` explains how an app wires all this.

## After the second review (co-review 6)

- The host's `syncApply` is async and saves `state.json` before returning. Only then does the client keep and
  save its shadow and `lastSeq`, so a crash can never leave the shadow ahead of the app's state.
- `SnapshotMerge.apply` (in `BrowserCore`) applies an update onto the live objects in place, by id. It is the one
  call each app makes.
- A mass delete is refused and the client rejoins: more than 20 deletes and more than half of everything, or
  every Space at once. A Space delete counts once, so deleting one large Space is still an edit.
- The seed claims only Spaces, favourites and settings. An unacknowledged seed is resumed at the next welcome.
- First join matches by id before name and honours the account's tombstones. `SyncState.read` tells a missing
  file from an unreadable one.
- No readable state: nothing is applied, `lastSeq` stays where it was, and sync stops with `stateUnreadable`.
- Also from the review:
  - settings from a newer app are kept;
  - the epoch is saved after the join;
  - a quick 4001 backs off;
  - pending pages are persisted;
  - saves are gathered up;
  - a plain own ack doesn't rebuild;
  - `lastActive` goes at most once a minute;
  - a clear marker skipped at first join stays skipped;
  - redirects are refused;
  - handshake statuses are probed with plain HTTP;
  - the position fallback is bounded.

## Steps (each test-first, each its own commit)

1. Package target and test target; `JSONValue`, `RecordKey`, `Position` (fractional keys) with tests against
   known outputs of the JavaScript package.
2. `RecordMapper` with exclusions, stable positions, unknown-field carry-over.
3. `SyncDiff` and `Shadow`.
4. `SnapshotBuilder` (rebuild) and the round-trip property: mapping a rebuilt snapshot gives back the records.
5. `Outbox`, ack handling, rejections, refused records.
6. First join, seed, rejoin.
7. History deltas and the `HistoryStore` API.
8. `PageSender` and `Debouncer`.
9. `SyncClient` with the fake transport and an in-memory fake of the server.
10. End-to-end against `wrangler dev` with locally signed tokens, if it can be made reliable; otherwise say so.
11. `swift test` for the whole package and `tools/dev.sh check`.
