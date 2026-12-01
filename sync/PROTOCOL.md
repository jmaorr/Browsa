# Browsa Sync wire protocol, version 1

This is what a Browsa client (the Swift code in `BrowserKit`) must do to talk to the sync server in this folder.
It follows the design in `docs/superpowers/specs/2026-11-30-sync-design.md`, including its "Revisions after
co-review" section, which wins where the two differ.

Words used below: a **record** is one synced thing (a Space, a tab, a setting...). A **change** is one edit a
device sends. **`seq`** is the number the server gives every change it accepts for a user, one higher each
time; it puts all of a user's changes in one order. A device's **shadow** is its saved copy of every record as
the server last sent it (the state it last synced), kept beside `lastSeq`.

## 1. Endpoints

Hosts: `sync.browsa.app` (production, not live yet) and the staging Worker `browsa-sync-staging` on
workers.dev (Clerk's development instance). All paths start with `/v1`.

| Method and path | Auth | Purpose |
|---|---|---|
| `GET /v1/health` | none | `200 {"ok":true}`. For monitoring only. |
| `GET /v1/sync` with `Upgrade: websocket` | required | The sync socket (sections 3 onwards). |
| `DELETE /v1/account` | required, unexpired | Delete everything stored for the user, then the Clerk user (section 10). |

Anything else is `404`; a known path with the wrong method is `405`. `GET /v1/sync` without
`Upgrade: websocket` is `426`.

### Authentication

- Send `Authorization: Bearer <Clerk session token>` on every request and every socket upgrade. Never put the
  token in the URL; a token in the query string is ignored (the request fails as unauthenticated).
- Ask Clerk for a fresh token for each request and each connection. Tokens live about a minute.
- The server checks the token **before** the request reaches the user's storage: the signature against
  Clerk's published keys, the issuer (pinned per environment), the expiry and not-before times, and the
  authorised party (`azp`) only when the token carries one. Socket upgrades get 5 minutes of clock tolerance;
  `DELETE /v1/account` gets none, so it needs a token that has not expired.
- The user is the token's `sub`. Nothing in the URL or in other headers chooses whose data is used; the server
  passes on only the headers a WebSocket upgrade needs. There is no way to reach another user's data.

A failed check fails the HTTP request or the WebSocket handshake itself; the socket is never opened and then
closed. Status codes (the body is a short plain-text reason, for logs only):

| Status | Meaning | Client should |
|---|---|---|
| `401` | No token, bad signature, wrong issuer, expired, malformed | Get a fresh token and retry with backoff. If Clerk says the session is gone, treat as "session lost". |
| `403` | Token's `azp` is not an authorised party | Not retry automatically; it is a configuration fault. |
| `410` | The account was deleted (section 10) | Stop syncing; sign out locally. |
| `503` | The server could not fetch Clerk's keys | Retry with backoff. This does not mean signed out. |

## 2. Records

Every record on the wire has this shape:

```json
{
  "kind": "tab",
  "id": "5C1E…",
  "seq": 1042,
  "deleted": false,
  "body": { "...": "..." },
  "fieldSeqs": { "page": 1042, "place": 977 }
}
```

- `kind`: one of `space`, `tab`, `folder`, `favourite`, `saved`, `setting`, `history`, `marker`.
- `id`: chosen by the client (a UUID string for most kinds; see the table). 1 to 200 characters, no control
  characters. Ids are unique per kind.
- `seq`: the `seq` of the last change that touched this record.
- `deleted`: `true` for a tombstone. A tombstone's `body` and `fieldSeqs` are `null`.
- `body`: a JSON object. The server only reads the fields named in the table below; **any other field is kept
  exactly as sent**, so fields added by a newer app survive edits from an older one.
- `fieldSeqs`: for each field in `body`, the `seq` of the change that last wrote it (section 7). Absent for
  `history` and `marker`.

### Kinds and the fields the server understands

| kind | id | fields the server reads (all others are opaque) |
|---|---|---|
| `space` | UUID | none (name, icon, colour, theme, `appearance`, `position`... are opaque) |
| `tab` | UUID | `place` (required on create), `page`, `lastActive`, `favouriteId` |
| `folder` | UUID | `place` (required on create; Pinned only) |
| `favourite` | UUID | none (`url`, `name`, `position`... are opaque) |
| `saved` | UUID | none (`url`, `title`, `savedAt`) |
| `setting` | the setting's key, e.g. `searchEngine` | `value` (the only field) |
| `history` | the normalised address | server-managed: `url`, `title`, `visitCount`, `lastVisitedAt` (section 8) |
| `marker` | `clear-history` or `remove-history:<history id>` | `before` (section 8) |

**`place`** (tabs and folders) is one value, written and merged as a whole, never field by field:

```json
{ "spaceId": "…", "section": "pinned", "parentId": null, "position": "a0V" }
```

- `spaceId`: string. `section`: `"pinned"`, `"today"` or `"archive"`. `parentId`: a folder id or `null`.
- **The Archive is one list for the whole account**, not part of any Space. A tab in section `archive` uses
  `spaceId: "archive"`. That id is reserved: it is not a Space, is never created as a `space` record (a
  `space` record with id `archive` is rejected `invalid`, whether created, edited or deleted), and survives
  every Space delete. A tab in section `archive` that names a real Space is stored with `spaceId: "archive"`
  (a repair). `spaceId: "archive"` with section `pinned` or `today` is rejected `invalid`.
- **Folders exist only in Pinned.** A folder's `place` must have `section: "pinned"` (anything else is rejected
  `invalid`), and a tab placed in `today` or `archive` always has `parentId: null` (the server clears a
  leftover parent instead of pulling the tab back into Pinned).
- `position`: the sort key within (`spaceId`, `section`, `parentId`). A string of `0-9`, `A-Z`, `a-z`, 1 to 128
  characters, compared byte by byte (ASCII order: digits, then upper case, then lower case). Use the
  "fractional indexing" scheme (`generateKeyBetween(a, b)`, as in the `fractional-indexing` package): moving
  one item changes only that item's `place`. Two items can end up with the same position (two devices
  inserting at the same spot); sort ties by `id`, and a device that notices a tie may give one of them a new
  position. Positions the server makes itself (section 6) are valid fractional-indexing keys whenever the
  positions around them are.

**`page`** (tabs) is one value: `{ "url": "https://…", "title": "…" }`.

**`lastActive`** (tabs) is a number, milliseconds since 1970. It merges as "the later time wins", whatever
order the changes arrive in. The server lowers any time more than 5 minutes ahead of its own clock to its
clock plus 5 minutes, so a device whose clock runs fast cannot hold a tab "active" for ever.

**`favouriteId`** (tabs) is a favourite's id or `null`. A link to a favourite the server does not have, or
has deleted, is stored as `null`. Send a favourite before the tabs that name it.

### What is never sent

Never send: private tabs or the Private Space; the Mac's Agent Space; Live Folders and the tabs they create;
tabs at device-only addresses (`browsa://`, `file://`, `localhost` and other local hosts, extension pages, tabs
on the Mac's Chromium engine); a tab's `interactionState` or `windowKey`; whether a folder is open; whether the
sidebar is open; the selected tab or Space; allowing certificate errors on local hosts; per-device settings
(see the design). Frecency and the history bookmark flag are not synced; each device works them out.

## 3. The socket

Messages are JSON objects in WebSocket **text** frames, one message per frame, at most **4 MiB** per frame.
Every message has a `type`. Unknown `type`s from the server must be ignored (forward compatibility).

Keep-alive: send the text frame `ping` (not JSON) whenever the socket has been quiet for 30 seconds; the server
answers `pong` without waking up.

A socket lives at most **60 minutes**. The server then closes it with code `4001`; reconnect at once with a
fresh token. This is normal, not an error, and must not count towards backoff.

Close codes from the server:

| Code | Meaning | Client should |
|---|---|---|
| `4001` | Maximum socket life reached | Reconnect now with a fresh token, no backoff. |
| `4003` | The account was deleted | Stop syncing, sign out locally. Do not reconnect. |
| `4004` | The user opened more than 32 sockets; this, the oldest, was closed to make room | Reconnect with backoff, as after a dropped connection. |
| `4400` | Protocol version not supported | Stop syncing and tell the user to update Browsa. |
| `1011` | Server fault, or this socket missed changes | Reconnect with backoff, catch up from `lastSeq`, resend the outbox. |

Backoff: exponential with jitter. Reset it only after the server's first message (`welcome`) on a new
connection, not when the socket merely opens.

**Sockets per user.** A user may have 32 sockets open. Opening another closes the oldest with `4004` and
accepts the new one, so a device whose old sockets died on a bad network never locks itself out.

**Rate.** Each socket has a budget of **changes**: 20 a second sustained, bursts of up to 2,000. A push costs one
per change, and a history batch one per entry; no push costs more than 2,000, so any allowed push can go through
after waiting. The seed that fills an empty account (section 9) costs nothing, which can happen only once per
account. A push the budget cannot cover is not applied and gets
`{"type":"error","code":"rate_limited","retryAfterMs":N}`; wait that long and send the same push again.

## 4. Connecting and catching up

1. Open the socket.
2. Send `hello`:

   ```json
   { "type": "hello", "protocol": 1, "lastSeq": 1042, "epoch": "3f0c…" }
   ```

   `lastSeq` is the last `seq` this device has applied (0 if it never synced with this account). `epoch` is
   the value from the last `welcome` it saw, or `null`. Nothing else may be sent before `hello` except `ping`.

3. The server answers `welcome`:

   ```json
   { "type": "welcome", "protocol": 1, "epoch": "3f0c…", "seq": 1100, "resync": null,
     "maxSocketSeconds": 3600, "limits": { "maxFrameBytes": 4194304, "maxChanges": 500,
     "maxSeedChanges": 10000, "maxHistoryEntries": 1000, "maxBodyBytes": 65536,
     "pageRecords": 500, "pageBytes": 1048576 } }
   ```

   - `seq`: the newest `seq` on the server.
   - `resync`: `null`, or a reason the device must rebuild from the server's state (section 9):
     `"too_far_behind"`, `"epoch_changed"` or `"ahead_of_server"`. When it is not `null`, the pages that
     follow start from 0 whatever `lastSeq` said.
   - Save `epoch`. If it ever changes, the account's storage was replaced.

4. The server then sends the first `page`:

   ```json
   { "type": "page", "records": [ … ], "through": 1060, "more": true }
   ```

   Records are in `seq` order, at most 500 per page and about 1 MiB (always at least one record). Apply them
   (section 6), then set `lastSeq = through` and save it. While `more` is `true`, ask for the next page:

   ```json
   { "type": "pull", "after": 1060 }
   ```

   The last page has `"more": false` and `through` equal to the newest `seq` on the server. From then on the
   connection is **live**.

5. Once live, send the outbox (section 5). **A `push` before the connection is live is refused** with error
   `not_live` and nothing in it is applied.

A record that changed again while you were catching up simply appears in a later page with its new `seq`. A
page holds each record's current state, not every change it went through.

**Live updates.** Once live, changes accepted from the user's other connections arrive as:

```json
{ "type": "changes", "records": [ … ] }
```

One accepted push can produce many records (deleting a Space deletes all its tabs), so its records may arrive
as several `changes` messages in a row, each within the page limits (500 records, about 1 MiB). Apply each as
it arrives, in order.

**The `lastSeq` rule.** On a live connection every accepted change reaches you exactly once, in order: your
own changes (and the server's repairs caused by them) in `ack` messages, everyone else's in `changes`. After
applying either, set `lastSeq` to the highest `seq` among its records (if higher). Before the connection is
live, only `page.through` moves `lastSeq`. If the server cannot deliver a change to a live socket it closes
that socket (`1011`), so a socket that stays open has missed nothing.

## 5. Sending changes

```json
{ "type": "push", "changes": [
  { "changeId": "9A1…", "kind": "tab", "id": "5C1…", "op": "set", "create": true,
    "fields": { "place": { "spaceId": "…", "section": "today", "parentId": null, "position": "a0" },
                "page": { "url": "https://example.com/", "title": "Example" } } },
  { "changeId": "9A2…", "kind": "tab", "id": "77B…", "op": "set", "baseSeq": 1042,
    "fields": { "page": { "url": "https://example.com/2", "title": "Example 2" } } },
  { "changeId": "9A3…", "kind": "tab", "id": "88C…", "op": "delete", "baseSeq": 1001 }
] }
```

- `changeId`: made by the client (a UUID), 1 to 100 characters, unique for ever. Keep a change in the outbox,
  with the same `changeId`, until an `ack` gives it a result. Sending it again is safe: the server applies each
  `changeId` at most once and answers a repeat with the original result. (The server remembers change ids for
  90 days, and at most the newest 500,000.)
- `op`:
  - `"set"` with `"create": true`: create the record. `fields` must be the **whole** record (a tab or folder
    must include `place`). If the record is deleted, this brings it back with a new `seq`; if it is live, it
    behaves as a plain `set`. Use it for records the device made, and to bring back something the user really
    re-created (for example, undoing a close).
  - `"set"` without `create`: write the named `fields` into a record the server already has; fields not named
    are left alone. A field set to `null` is stored as `null`. **A plain `set` for an id the server has never
    seen (or has forgotten, section 9) is rejected `unknown_record`**, so a device with stale state cannot
    bring something back by accident. An edit to a deleted record is `ignored` (`deleted`).
  - `"delete"`: delete the record (it becomes a tombstone). Deleting a record the server has never seen leaves
    a tombstone, so other devices learn of it if they have it.
  - `"merge"`: history batches only (section 8).
- `baseSeq`: the `seq` of this record this device had last applied (0 if it has never seen the record). See
  section 7.
- At most 500 changes per `push` (10,000 for a seed), and each record's body at most 64 KiB once merged.
- Changes in one `push` are applied in the order given, one at a time; one change being rejected does not stop
  the others (except a seed, which is all or nothing).

The server answers every `push` with an **ack**, which may be split into several `ack` messages in a row when
it carries many records:

```json
{ "type": "ack", "more": true,  "results": [], "records": [ …first 500… ] }
{ "type": "ack", "more": false,
  "results": [
    { "changeId": "9A1…", "status": "applied", "seq": 1101 },
    { "changeId": "9A2…", "status": "applied", "seq": 1102, "overwrote": [] },
    { "changeId": "9A3…", "status": "ignored", "reason": "deleted" }
  ],
  "records": [ … ] }
```

Apply each part's `records` as it arrives, in order. The results come only in the last part (`more: false`).
Each part is within the page limits (500 records, about 1 MiB).

`status` is one of:

| status | Meaning | Client should |
|---|---|---|
| `applied` | Accepted; `seq` is its `seq`. | Remove from outbox. |
| `ignored` | Nothing to do. `reason`: `deleted` (an edit to a deleted record), `unchanged` (it changed nothing), `cleared` (history older than a clear marker). | Remove from outbox; apply `records`. |
| `rejected` | Refused. `reason` and `message` say why (table below). | Remove from outbox; undo locally using `records`. |

A repeated `changeId` returns the original result with `"duplicate": true` added.

**If the server fails part-way through a push**, it still sends an ack for the changes it finished (their
results only; the ack may hold fewer results than changes sent), delivers those changes to your other devices,
then sends `{"type":"error","code":"internal"}` and closes with `1011`. Changes with no result stay in the
outbox and are sent again after reconnecting; change ids make that safe.

Rejection reasons:

| reason | message | When |
|---|---|---|
| `invalid` | (describes the problem) | Unknown kind, bad id, bad `place`, a folder outside Pinned, `spaceId: "archive"` outside the Archive, a `space` record with id `archive`, wrong `op` for the kind, missing `place` on create, a setting with fields other than `value`. |
| `too_large` | "This item is too large to sync." | The merged body is over 64 KiB, or a history batch has more than 1,000 entries. |
| `loop` | "A folder can't be moved inside itself." | A folder's new `place` would put it under itself or one of its descendants. |
| `last_space` | "The last Space can't be deleted." | Deleting this Space would leave the user with none. The client keeps the Space. |
| `not_empty` | "This account already has data." | A seed sent to an account that is not empty (section 9). |
| `unknown_record` | "This item is not on the server. Send it as a create." | A plain `set` for an id the server does not have. |
| `quota` | "This account has reached its storage limit." | Over a per-user limit (section 12). |

`ack.records` holds the current state of every record the push touched or tried to touch: what was written,
any repairs the server made because of it (section 6), and, for ignored and rejected changes, the record as
the server has it (if it has it). Apply them like any other records.

## 6. Applying records, and what the server repairs

**Applying.** For each record received: if you already have it with a `seq` greater than or equal to this one,
skip it. Otherwise replace your copy (and your shadow copy) with it (a tombstone means delete it locally). Then
re-apply on top any changes still in your outbox for that record, so a pending local edit is not lost from the
screen while it is in flight. Applying remote records must not itself create outbox entries.

**Conflicts.** The server applies changes in the order they arrive, field by field: for each field a change
names, the later arrival wins. `place` and `page` are single fields, so they are never mixed from two
changes. `lastActive` keeps the later time. An edit to a deleted record is dropped (`ignored`, `deleted`)
unless it is a `create` (section 5).

**Repairs.** The server never stores a dangling reference. When it accepts a change it may change other
records too; each such repair is a change of its own with its own `seq`, and is sent to every device.

| Event | Repair |
|---|---|
| A Space is deleted | Every tab and folder whose `place.spaceId` is that Space is deleted. |
| A folder is deleted | Its direct children (tabs and folders) move into the folder's own parent, in the folder's Space and section, at the folder's old spot: they keep their order among themselves and get new positions between the folder's position and the next item after it. |
| A folder moves to another Space or section | Every tab and folder inside it, at any depth, moves to the same Space and section (their `parentId` and `position` stay). |
| A folder is created | Anything already placed in it (children sent before their folder) takes its Space and section. |
| A favourite is deleted | Every tab whose `favouriteId` named it gets `favouriteId: null`. |
| A tab names a favourite the server does not have, or has deleted | Its `favouriteId` is stored as `null`. |
| A tab or folder is placed in a deleted folder | It is placed in that folder's parent instead (repeating while that is deleted too). |
| A tab or folder is placed in a live folder | Its `spaceId` and `section` are set to the folder's. |
| A tab is placed in Today or Archive with a `parentId` | The `parentId` is cleared. |
| A tab is placed in the Archive naming a real Space | Its `spaceId` is set to `archive`. |
| A tab or folder is placed in a deleted Space | It is deleted. |

A `place` naming a Space or folder the server has not seen yet is accepted as it is (the parent may arrive in a
later change). Send parents before children when you can.

## 7. Stale offline edits (a known limit)

Last-writer-wins is by **arrival**. A device that was offline for a day and then sends an old edit wins over
newer edits from other devices to the same field. The protocol does not prevent this; it makes it visible:

- Every record carries `fieldSeqs`, the `seq` that last wrote each field.
- Each change carries `baseSeq`. In an `applied` result, `overwrote` lists the fields this change replaced that
  had been written after `baseSeq`, that is, edits this device had never seen. A client may show or log this.
- A client can tell that its own change lost: a later record arrives in which a field's `fieldSeqs` value is
  greater than the `seq` its `ack` gave.

## 8. History

History is not live. A device uploads, every few minutes and on going to the background, what changed since its
last upload, as **additions**, not totals:

```json
{ "type": "push", "changes": [
  { "changeId": "<batch id>", "kind": "history", "op": "merge", "entries": [
    { "id": "example.com/path", "url": "https://example.com/path", "title": "Example",
      "visits": 3, "lastVisitedAt": 1764460800000 }
  ] }
] }
```

- `changeId` is the batch id; the server applies a batch at most once. Resend an unacknowledged batch with the
  same id and the same entries.
- `id` is the normalised address (the same rule on every device); at most 1,000 entries per batch (more is
  rejected `too_large`).
- `visits`: visits added since the last upload (0 or more). `lastVisitedAt`: the latest visit, ms since 1970.
  Like `lastActive`, it is lowered to the server's clock plus 5 minutes if it is later than that.
- The server keeps one row per `id`: `visitCount` is the sum of all `visits`; `lastVisitedAt` is the latest;
  `title` and `url` come from the entry with the latest visit.
- Each changed row is sent back as a `history` record with its own `seq`. The batch's result `seq` is the
  highest of them.
- A batch that would take the user over the history-row limit is rejected `quota` as a whole.

**Clearing.** Clearing history and removing one entry are `marker` records sent with `op: "set"` (with or
without `create`):

- `{ "kind": "marker", "id": "clear-history", "fields": { "before": <ms> } }`: forget every history row whose
  `lastVisitedAt` is at or before `before`.
- `{ "kind": "marker", "id": "remove-history:<history id>", "fields": { "before": <ms> } }`: forget that one
  row if its `lastVisitedAt` is at or before `before`.

`before` is lowered to the server's clock plus 5 minutes if it is later than that, so a device whose clock runs
fast cannot block future history. The server keeps the later `before` if two arrive. It deletes the matching
rows outright (they get no tombstones); every device, on receiving a marker, deletes its own matching rows
(but see first join, section 9). Later uploads of a visit at or before a marker's time are ignored
(`reason: "cleared"`), so an offline device cannot bring cleared rows back. An entry whose `lastVisitedAt` is
after the marker starts a new row; its `visits` may include a few visits from before the clear (a known
inaccuracy). The `clear-history` marker is kept for ever; `remove-history:` markers for 90 days.

## 9. Retention, resync and first join

- Tombstones and `remove-history:` markers are kept for **90 days**, then removed.
- The server tracks the highest `seq` it has removed. A device whose `lastSeq` is below that is **too far
  behind**: it may have missed a delete. Its `welcome` says `resync: "too_far_behind"`.
- `resync: "epoch_changed"`: the device's `epoch` differs from the server's (its storage was replaced).
  `resync: "ahead_of_server"`: the device's `lastSeq` is higher than the server's `seq`.

**Resync (a device that has synced with this account before).** On any `resync`, the pages from 0 are the
account's whole current state. The device must **not** run first join: that would bring back everything that
was deleted while it was away. Instead, once the last page has arrived:

1. Every local record that is in the device's **shadow** (it was synced before) but is not in the server's
   state was deleted elsewhere: delete it locally, and drop any outbox entries for it.
2. Every record in the server's state replaces the local copy (and the shadow), as in section 6.
3. Local records that were **never synced** (not in the shadow; made while offline or before signing in) are
   sent as creates (`create: true`).
4. Outbox entries for records that still exist are sent as usual. A plain `set` for a record the server no
   longer has is rejected `unknown_record`; drop it.

**First join (a device that has never synced with this account).** Runs once per device per account, as in the
design ("Signing in on a device that already has data"): the device merges its local data with the account's
state from the pages (Spaces matched by name, and so on) and sends the result as creates. One rule for history:
**a `clear-history` or `remove-history:` marker whose `before` is earlier than the moment this device joined is
not applied to the device's own never-synced local history** (it records a clear made on other devices before
this one belonged to the account). The device keeps those rows locally. When it uploads them the server will
ignore the ones at or before the marker's time (`cleared`), so they stay on that device only; rows newer than
the marker sync as usual.

**Seeding an empty account** (two devices joining at once). A device whose first catch-up showed an empty
account (no records of kinds `space`, `tab`, `folder`, `favourite`, `saved` or `setting`, live or deleted)
sends its whole state as one push flagged `seed`:

```json
{ "type": "push", "seed": true, "changes": [ … every Space, tab, folder, favourite, saved site, setting … ] }
```

- Inside a seed, `set` creates records even without `create: true`.
- If the account is still empty, the server applies the whole batch at once (all or nothing).
- If not, it applies none of it: every result is `rejected` with `reason: "not_empty"`, and the server
  immediately restarts catch-up on that connection with a `page` from 0 holding the current state
  (`"reset": true` on that page). The connection is not live again until that catch-up ends. The device then
  runs first join against that state and pushes the merge as ordinary changes.
- Send history after seeding, as ordinary batches.

## 10. Deleting the account

`DELETE /v1/account` with an unexpired token. The server:

1. Marks the user's storage as deleted for good, removes everything else in it, and closes every open socket
   for the user with code `4003`.
2. Deletes the Clerk user through Clerk's Backend API. If Clerk cannot be reached or refuses, the server keeps
   retrying by itself (after 1 minute, then doubling, at most every 6 hours) until it succeeds.

| Status | Body | Meaning |
|---|---|---|
| `200` | `{"deleted":true}` | Both steps done. |
| `502` | `{"deleted":false,"step":"clerk","dataDeleted":true,"retrying":true}` | Data gone; the Clerk user is not deleted yet, and the server will keep trying. Sending the request again is safe and tries again at once. |
| `500` | `{"deleted":false,"step":"data","dataDeleted":false}` | Nothing changed. Retry. |
| `503` | `{"deleted":false,"step":"config","dataDeleted":false}` | The server is not configured to delete users. |
| `401` / `403` | text | As in section 1. |

Report success to the user only on `200`. On `502` the app may tell the user their data is gone and the account
will finish deleting shortly. After deletion every connection for that user id gets `410` and any write that
reaches it is refused, so another device's open socket or outbox cannot fill the account again. Data on the
devices stays.

## 11. Errors on the socket

```json
{ "type": "error", "code": "hello_required", "message": "Send hello first." }
```

| code | When | Connection |
|---|---|---|
| `bad_message` | Not JSON, no `type`, unknown `type`, or a malformed field | stays open |
| `hello_required` | Anything but `hello` before `hello` | stays open |
| `already_live` | `pull` on a live connection | stays open |
| `not_live` | `push` before catch-up has finished | stays open; nothing applied |
| `too_large` | Frame over 4 MiB, or too many changes in one push | stays open; nothing in it was applied |
| `rate_limited` | Sending changes faster than the socket's budget (section 3); `retryAfterMs` says how long to wait | stays open; nothing applied |
| `unsupported_protocol` | `hello.protocol` is not 1 | closed with `4400` |
| `account_deleted` | The account was deleted while connected | closed with `4003` |
| `internal` | A fault on the server | closed with `1011` |

## 12. Limits

| Limit | Value |
|---|---|
| Frame | 4 MiB |
| Changes per push | 500 (seed: 10,000) |
| History entries per batch | 1,000 |
| Record body (merged) | 64 KiB |
| `id` | 200 characters |
| `changeId` | 100 characters |
| `position` | 128 characters of `0-9A-Za-z` |
| Records per page, `changes` message or ack part | 500, and about 1 MiB |
| Socket life | 60 minutes |
| Open sockets per user | 32 (another closes the oldest with `4004`) |
| Changes per socket | 20 per second sustained, bursts of 2,000; one per change, one per history entry; the first seed free (more: `rate_limited`) |
| Records per user, live and deleted, by kind (more: `quota`) | Spaces 1,000; tabs 100,000; folders 20,000; favourites 10,000; saved sites 50,000; settings 1,000 |
| History rows per user | 500,000 |
| `remove-history:` markers per user | 100,000 |
| Stored data per user | 1 GiB (more: `quota`) |
| Remembered change ids | 90 days, at most the newest 500,000 |
| Tombstones and `remove-history:` markers | 90 days |
| Clock tolerance on token times | 5 minutes for sockets, none for account deletion |
| Device times accepted ahead of the server's clock | 5 minutes |

## 13. Versions

`hello.protocol` is 1. A server that cannot speak a client's version closes with `4400`. Additive changes
(new fields in records, new message types the client may ignore, new record kinds an old client does not
send) do not change the version; anything an old client would misread does.
