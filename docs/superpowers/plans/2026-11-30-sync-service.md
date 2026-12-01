# Plan: the Browsa Sync server (`sync/`)

Date: 30 November 2026. Implements the server half of `docs/superpowers/specs/2026-11-30-sync-design.md` and the
account-deletion part of `docs/superpowers/specs/2026-11-30-account-design.md`. Local development and tests
only: nothing is deployed and no Cloudflare resources are created.

## What gets built

A Cloudflare Worker, `browsa-sync`, in a new top-level `sync/` folder, written in TypeScript:

| File | Purpose |
|---|---|
| `sync/PROTOCOL.md` | The wire protocol the Swift client implements. Written first, then kept in step with the code. |
| `sync/README.md` | Running tests and `wrangler dev`, configuration and secrets, intended host `sync.browsa.app`. |
| `sync/wrangler.jsonc` | Worker config: one Durable Object binding (`SYNC`, class `UserSync`, SQLite), non-secret vars. |
| `sync/src/index.ts` | The Worker: routes, token check before anything reaches the Durable Object, account deletion. |
| `sync/src/auth.ts` | Clerk session token verification with `jose` against the JWKS URL from config. |
| `sync/src/user-sync.ts` | The Durable Object (PartyServer `Server`, hibernating WebSockets, SQLite). |
| `sync/src/store.ts` | The SQLite schema and the merge rules, as plain functions over `SqlStorage`, so they are testable. |
| `sync/src/protocol.ts` | Message types, limits and validation shared by the Worker and the Durable Object. |
| `sync/test/*.test.ts` | Vitest tests run inside workerd with the Cloudflare Vitest plugin. |

## Decisions

- **Routing.** The client never names a room. The Worker verifies the token, then sends the request to the
  Durable Object named by the token's `sub`. There is no path by which one user's token reaches another's
  object. A failed check is an HTTP 401 or 403 on the upgrade request itself.
- **Tests inject keys, not a switch.** Tests sign tokens with a key pair they generate and answer the JWKS URL
  with its public key by stubbing `fetch`. Production code has no "skip auth" branch.
- **Server order is the truth.** The Durable Object assigns `seq` in arrival order. Field-level last-writer-wins
  then needs no per-field clocks: a later arrival overwrites the fields it names. Records carry their latest
  `seq`, so catch-up is "records with `seq` greater than N, in `seq` order, in pages".
- **Every change a caught-up connection should know about reaches it exactly once, in order**, either in an
  `ack` (its own changes and their cascades) or a `changes` broadcast (everyone else's). That is what lets the
  client keep a single `lastSeq`.
- **Tombstones** keep only the references needed to repair children, for 90 days. A daily alarm prunes them and
  raises a "horizon" seq. A device whose `lastSeq` is below the horizon, or from a different storage epoch, is
  told to resync from scratch (first join).
- **History** uses merge rules rather than last-writer-wins, and markers (clear all, remove one entry) rather
  than tombstones for its deletes. The clear-all marker is never pruned.
- **Account deletion** wipes the Durable Object (`deleteAll`, which also clears its alarm), closes its sockets,
  then deletes the Clerk user through the Backend API. Success only if both succeed. Retrying is safe.
- **Test package.** The brief names `@cloudflare/vitest-pool-workers`; Cloudflare has renamed it to
  `@cloudflare/vitest-plugin` (same API). The renamed package is used. WebSocket tests with Durable Objects
  need `--max-workers=1 --no-isolate` (a documented limitation), so tests use distinct user ids.

- **Co-review revisions** (appended to the design the same day) are built in: `place` and `page` as single
  values, `lastActive` by later time, revive by create, the last Space protected, favourite repairs, a 60-minute
  socket life, a permanent deleted mark, history as additions in batches, Saved Sites, `baseSeq` and per-field
  seqs, the seed step, and unknown fields kept.

## Steps (each a commit)

1. This plan.
2. `sync/` scaffold: `package.json`, `tsconfig.json`, `wrangler.jsonc`, `vitest.config.ts`, `.gitignore`,
   `npm install`, `package-lock.json`.
3. `PROTOCOL.md`.
4. Token verification and the Worker's routing, with auth tests.
5. The store (schema, merge, repairs, history, markers, catch-up, pruning) and the Durable Object.
6. Multi-device tests for every scenario in the brief.
7. Account deletion and its tests.
8. README; final type check and test run.

## Out of scope

The Swift client, the Clerk instance, DNS, deployment, the privacy page.
