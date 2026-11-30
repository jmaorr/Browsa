# Browsa Sync: the same Spaces, tabs, favourites, history and settings on every device

Date: 30 November 2026. Status: agreed with Josh in conversation.
Depends on: the account design (`2026-11-30-account-design.md`) and the iOS parity design (in the
`claude/ios-parity` branch, `docs/superpowers/specs/2026-11-30-ios-parity-design.md`).

## Why

Someone who uses Browsa on a Mac and a phone should put one down, pick the other up, and find the same Spaces,
pinned tabs, folders, favourites and open tabs, on the pages they were on.

## Goals

- One shared set of tabs per Space across a person's devices (not a "tabs from your other device" list).
- A change on one device reaches the others within a second or two when they are online, and on next launch
  or return to the foreground when they are not.
- Optional. Off until the user signs in under Settings › Sync. Not part of onboarding.
- Simple enough to reason about: the server puts every change in one order, and there is no CRDT.

## Not goals

- End-to-end encryption. The server can read what it stores. Josh chose this for simplicity; the privacy page
  will say so.
- Syncing sign-ins, cookies, passwords, back/forward history, scroll position or form contents.
- Syncing Boosts, margin notes, Space Routing rules, split views, extensions, shortcuts. Later, perhaps.
- Sharing anything between different people.

## What would make this a failure

- A tab, folder or favourite deleted on one device comes back.
- Signing in on a second device loses anything that was on either device.
- Two devices bounce a tab's address back and forth.
- A fault in sync damages the local `state.json` of someone's real Browsa.

## What syncs

| Thing | Notes |
|---|---|
| Spaces | name, icon, colour and theme, order |
| Pinned tabs and folders | including nesting and order; a Live Folder's set-up, not its unread state |
| Favourites | including order and custom name |
| Today tabs | address, title, last-active time, order, owning favourite, custom title |
| Archive | the archived tab list; the act of archiving is itself a synced change |
| History | one row per address, merged; see below |
| Settings | the shared ones; see below |

Never synced: private tabs and the Private Space; the Mac's Agent Space; a tab's `interactionState`; which Mac
window owns a tab (`windowKey`); which tab or Space is selected on a device; anything at an address that only
means something on one device (`browsa://`, `file://`, `localhost` and other local hosts, extension pages, tabs
on the Mac's Chromium engine). Such tabs stay on their device.

### Settings

- One value everywhere: search engine, remote suggestions, archive-after, content blocking and filter groups,
  cookie banners, clean links, hosts with blocking off, the Space for links from other apps, new tabs below
  the current tab, per-site desktop overrides.
- Per device, never synced: sidebar width and docking, panel state, site zoom, reader text size, shortcuts,
  certificate exceptions, camera, microphone and location permissions per site, desktop sites when unfolded,
  developer tools, the agent token, profiles and which profile a Space uses.

## How it works

### The server

- A new Cloudflare Worker, `browsa-sync`, in a new `sync/` folder in the repository, with one Durable Object
  per user (named by the Clerk user ID) built on PartyServer, storing rows in the object's SQLite.
- The Worker verifies the Clerk token before a request or WebSocket upgrade reaches the Durable Object, and
  routes only to the object named for the token's user. A failed check fails the handshake; it is never
  "accept, then close".
- Hosted at `sync.browsa.app`.

### Records

Everything synced is a record: `kind` (space, tab, folder, favourite, setting, history), `id`, a JSON body,
`deleted`, and `seq`. `seq` is a number the server assigns, one higher for every change it accepts for that
user. Records refer to each other by id: a tab names its Space, its section (pinned, today or archive), its
parent folder if any, and its position.

- Order within a list is a sortable position string per item (fractional indexing), so moving one item changes
  one record.
- A delete sets `deleted` and keeps the row as a tombstone for 90 days, so a device that was away learns of
  it. A device away for longer than that is treated as joining afresh.
- Conflicts: the server applies changes in the order they arrive, field by field within a record. The last
  writer wins for each field. An edit to a record that is already deleted is dropped.
- A change that would leave something dangling is repaired on the server: a tab whose Space was deleted is
  deleted with it; a tab whose folder was deleted moves to the folder's parent.

### Devices

- Each device keeps the last `seq` it has applied and an outbox of its own unsent changes, both saved to disk
  beside `state.json`.
- Connecting: open the WebSocket with a fresh token, send "everything after seq N", apply what comes back,
  then send the outbox. Changes from other devices arrive on the socket as they happen.
- iOS loses the socket when it goes to the background and catches up on return. The Mac stays connected.
- Reconnects use a fresh token every time and back off (with jitter) after failures. Backoff is reset only
  after the server's first message on a new connection, not on the socket merely opening.
- Local changes are detected by comparing the snapshot before and after a save, record by record, so the
  existing code that edits `Space` and `BrowserTab` does not need to announce each edit. This comparison is a
  pure function in `BrowserKit` with unit tests.
- Applying remote changes goes through the same state owner as local edits (`BrowserState` on iOS, `Library`
  on the Mac), on the main actor, and does not itself produce outbox entries.
- Sync code never writes `state.json` directly.

### Tabs that navigate

- A tab's address is sent after the main frame has committed and stayed put for a moment (about 1.5 seconds),
  not on every redirect or history-API change.
- An address that arrived from sync is loaded only when the tab is next shown; tabs arriving from another
  device never load pages by themselves.
- If the tab is on screen when a new address arrives, the page follows it, unless the user is typing into a
  field on that page, in which case it follows on the next return to the foreground.
- A change of address caused by loading a synced address (a redirect to a mobile site, say) is not sent back.
  Only navigation the user started on this device is sent.
- Each device keeps its own back and forward list.

### Archiving

- A tab's last-active time syncs, so a device does not archive a tab that is in use elsewhere. A device
  archives only tabs whose synced last-active time is past the limit, and only while it is connected and
  caught up; the archive move is then an ordinary synced change.

### History

- A device uploads what changed since its last upload, in batches, a few minutes apart and on going to the
  background. Not live.
- Rows are keyed by the normalised address. Merging: visit counts add, the later date wins, the title from
  the later visit wins, the bookmark flag stays set once set.
- "Clear history" and removing one entry are synced markers with a time, kept like tombstones, so a device
  that was offline does not upload the old rows again.

### Signing in on a device that already has data (first join)

Runs once per device per account.

1. The device saves a copy of its `state.json` and `history.json` as they were, in a `Browser/before-sync/`
   folder, so the merge can be undone by hand.
2. Spaces are matched by name, ignoring case and surrounding spaces. A matched local Space takes the account's
   id; the account's icon, colour, theme and order win. Unmatched local Spaces are added to the account.
3. All tabs are kept. In each Space the device's pinned tabs and folders go after the account's, and its Today
   tabs after the account's Today tabs. No tabs are removed as duplicates.
4. Favourites merge by normalised address; the account's order comes first and new ones follow.
5. Archives are combined, newest first, to the existing limit of 500. History merges by the rule above.
6. For synced settings the account's values win. Per-device settings are untouched.
7. Anything on the device that pointed at a Space id that changed is repointed: the Space for outside links,
   Space Routing rules, Live Folder owners, the Agent Space id.

If the account is empty (first device), the device's data simply becomes the account's.

### Signing out and deleting

- Signing out stops sync and keeps everything on the device as it is.
- Signing in afterwards with a different account runs first join again against that account.
- Deleting the account removes all records for the user from the Durable Object, then the Clerk user.

### Safety while this is being built

- Sync is behind a setting that is off by default, and in Browsa Dev only until Josh says otherwise.
- The Worker and the merge code are tested without any app: unit tests for the snapshot comparison, the merge
  and first join in `BrowserKit`; Worker tests that drive two fake devices through conflicting edits, deletes,
  long absences and reconnect storms.
- Costs: the Durable Object uses WebSocket hibernation, so an idle connection costs nothing.

## Left to the builder

- The wire format of messages, the SQLite schema, and message batching.
- How the Settings › Sync pane looks: signed-out explanation, sign-in, status ("Up to date", "Offline, 3
  changes waiting"), sign out, delete account.
- The exact debounce and batch timings, within the behaviour above.

## Calls made without Josh (for him to check)

- Tombstones kept 90 days.
- A deleted Space takes its tabs with it; a deleted folder's tabs move up a level.
- Tabs at device-only addresses stay local rather than showing as placeholders elsewhere.
- Profiles and which profile a Space uses are per device.
- A Live Folder's set-up syncs; its unread state does not.
- The `before-sync` copy on first join.
- Hosting at `sync.browsa.app`.

## Revisions after co-review (30 Nov)

An independent review of this design led to the changes below. Where they differ from the sections above,
these win. The server (`sync/`) and its wire protocol (`sync/PROTOCOL.md`) are built to match them.

1. **A tab's or folder's place is one value.** `place` holds the Space id, the section (pinned, today or
   archive), the parent folder id (or none) and the position string. It is written and merged as a whole,
   never piece by piece, so two devices moving the same tab cannot leave it half in one place and half in
   another. When the server accepts a place it refuses a folder move that would put a folder inside itself or
   one of its own descendants, and repairs a place whose Space or parent folder no longer exists: a missing
   parent folder is replaced by that folder's own parent, and a missing Space deletes the tab or folder.
2. **A tab's page is one value.** `page` holds the address and the title together. `lastActive` is merged as
   "the later time wins", not "the later arrival wins".
3. **Reviving a deleted record.** A change marked as a create, carrying the whole record, for an id that is
   deleted brings the record back with a new `seq`. An ordinary field edit to a deleted record is still
   dropped.
4. **The last Space cannot be deleted.** The server refuses a Space delete that would leave the user with no
   Spaces. That one change is rejected with a reason the client can show; other changes sent with it still
   apply, and the client keeps its Space.
5. **Deleting a favourite** clears the favourite link on every tab that named it, so those tabs become
   ordinary Today tabs. The server makes this repair as changes of its own, each with its own `seq`, so every
   device learns of it.
6. **Sockets.** The Durable Object is chosen only from the verified token's user id, never from anything in the
   URL. The token travels in the `Authorization` header, never in the URL. The issuer is pinned per
   environment, and the authorised party is checked only when the token carries one. A socket lives at most
   60 minutes: the server then closes it with a specific code and the client reconnects with a fresh token.
7. **Account deletion** first marks the user's object as deleted for good, then removes everything else in
   it, closes every open socket with a specific code, and from then on refuses every connection and write for
   that user id with a clear error, so a second device's open socket or queued changes cannot fill it again.
8. **History is sent as additions, not totals.** For each address a device sends the visits added since its
   last upload, its latest visit time and title, inside a batch with an id the device makes up. The server
   applies a batch at most once and keeps the totals. Frecency is not synced (each device works it out from
   the count and date), and neither is the bookmark flag (each device works it out from favourites).
9. **Saved Sites** (iOS) sync as their own kind of record: id, address, title, time saved.
10. **Stale offline edits.** Each change says which `seq` of the record the device had last seen. The server
    still lets the later arrival win, but records which change last wrote each field and returns that, so a
    device can tell when its change has been overwritten, or when it overwrote one it had not seen. This is a
    known limit, written down in the protocol.
11. **Two devices joining an empty account at once.** Matching Spaces by name happens on the device, so the
    server offers a single "claim or fetch" step: a device that wants to fill an empty account sends its whole
    state as one batch marked as a seed. The server applies it only if the account is still empty; otherwise
    it rejects the whole batch and sends the account's current state, and the device runs first join against
    that instead.
12. **Old and new app versions together.** Devices send only the fields they changed, and the server keeps any
    field it does not know about untouched, so a newer app's fields survive edits from an older one.

**Per device, never sent:** whether a folder is open, whether the sidebar is open, the selected tab and Space, a
tab's `interactionState` and `windowKey`, and allowing certificate errors on local hosts. A Space's
`appearance` syncs with its theme. Live Folders, and the tabs they create, stay on their device in this
release and are never sent (this replaces "a Live Folder's set-up syncs" above).
