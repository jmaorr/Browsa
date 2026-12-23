# Private sync: the server keeps your tabs without being able to read them

Date: 22 December 2026. Status: **a proposal for Josh. Nothing here is built.**
Changes one decision in `2026-11-30-sync-design.md`, which left out end-to-end encryption to keep sync simple.

## The idea in short

Each device encrypts what it sends, with a key only your own devices have. The server keeps ordering changes and
settling conflicts exactly as it does now, because it does that with ids, positions and times, not with addresses or
titles. There is still no CRDT and no merging on the devices.

It's cheapest to do before many people sync: every account that already has data needs the switch-over below.

## What the server can see

| | Today | With this |
|---|---|---|
| Addresses, page titles, names of Spaces, folders and favourites | yes | no |
| Values of synced settings | yes | no |
| Which settings are synced (their names) | yes | yes |
| How many Spaces, tabs, folders and history rows there are, and how they're arranged | yes | yes |
| When a tab was last used, when a page was last visited and how often | yes | yes |
| Who the account belongs to, and when its devices connect | yes | yes |

The last three rows stay because the server uses them: to repair a tab whose folder was deleted, to clear history up to
a time, and to add up visits from several devices. The privacy page has to say so.

## How it works

### The key

- One random 256-bit key per account, made by the first device that syncs. Two keys are derived from it (HKDF): one to
  encrypt, one to make history ids.
- It never goes to the server in any form.

### What gets encrypted

Each field is sealed on its own (AES-GCM, from CryptoKit), so "the last writer wins, field by field" still works.
The record's kind, id and field name are bound to the sealed value, so the server can't move one title to another tab
without the device noticing.

| Record | Sealed | Left readable |
|---|---|---|
| space, favourite, saved | every field except `position` | `position` |
| tab | `page`, custom title and any field the server doesn't read | `place`, `lastActive`, `favouriteId` |
| folder | name, icon, colour | `place` |
| setting | `value` | its key |
| history | `url`, `title` | `visits`, `lastVisitedAt` |
| marker | nothing | `before` |

### History ids

This is the one part that needs a new idea. A history row's id is the address itself, so that visits from two devices
land in the same row. Instead the id becomes a keyed hash of the address (HMAC-SHA256 with the second key). Every
device of yours works out the same id for the same page; without the key it says nothing. `remove-history:<id>` uses
the same id.

### The server

According to `sync/PROTOCOL.md`, fields the server doesn't list are kept exactly as sent, so most of this needs no
server change. What does:

- Protocol version 2. An app that only knows version 1 is told to update, instead of showing sealed text as a title.
- Sealed text is about a third longer. The limit on a history title (2,048 characters) needs raising, or titles need
  cutting to about 1,400 bytes before sealing.
- `page` must be an object today, so a sealed page is sent as `{ "sealed": "…" }`.

## Getting the key to your other devices

This decides whether it still feels simple.

1. **iCloud Keychain (proposed).** The key is a synced keychain item shared by the Mac and iPhone apps. Someone who uses
   iCloud Keychain signs in on a second device and it just works: no code, no extra password.
2. **A recovery code** for everyone else, and in case iCloud isn't available. It's shown once when sync is turned on,
   with Copy and Save, and can be shown again from a device that already syncs.

Later, perhaps: approving a new device from an old one with a QR code.

**To check first, because the design depends on it:** a synced keychain item shared between the Mac and iOS apps needs a
keychain access group on both, and the Mac app is signed with Developer ID outside the App Store. The Mac app has no
such entitlement now. Try it with Browsa Dev before building anything else.

## If the key is lost

Every device has its own full copy of your tabs and history, so losing the key only loses the server's copy: a device
that still has the data makes a new key and uploads it again. The data is gone only if every device and the recovery
code are lost. Browsa can't recover it, and support can't either.

## Accounts that already sync

1. The updated app makes the key and offers the recovery code.
2. It tells the server to start the account over, encrypted, and uploads its own copy. The server deletes the readable
   rows in the same step. Durable Objects can restore an earlier state for a while (Cloudflare's point-in-time
   recovery), so the old copy isn't gone at once. The privacy page should say how long.
3. The account's other devices stop syncing until they're updated and have the key, then join as in "first join".

## What this doesn't protect against

- Someone using one of your unlocked devices.
- A server that lies by leaving out changes or sending old ones again. It can't invent or read them.
- A tampered build of Browsa.

## What it costs

- **Apps:** a small sealing layer between `RecordMapper` and `SyncClient`, key storage, two screens (recovery code, "enter
  your code"), and the switch-over. `SyncDiff`, the outbox and first join keep working on readable data.
- **Server:** the version check, the limits, and "start over encrypted".
- **Support:** "I lost my code" has no answer except uploading again from a device.
- **Never possible afterwards:** seeing your tabs on a website, or any feature where the server reads them.

## Tests

- Two fake devices with the same key: every existing sync test, sealed.
- The server's storage, searched for an address, a title and a Space name after a full sync: none found.
- The wrong key, a value moved to another record, and a cut-off value are refused, and never overwrite good local data.
- The switch-over with an old device still connected.

## What Josh needs to decide

1. Is it worth it, given the support cost and never being able to read synced data on the server?
2. Is iCloud Keychain plus a recovery code the right way to share the key?
3. On for everyone, or a choice? The proposal is everyone: one kind of sync is simpler than two.
4. Before or after the next release?
