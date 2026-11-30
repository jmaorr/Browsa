# browsa-sync

The server for Browsa Sync: a Cloudflare Worker with one Durable Object per signed-in user. It keeps a user's
Spaces, tabs, folders, favourites, saved sites, settings and history, and passes changes between their devices.

- Design: `docs/superpowers/specs/2026-11-30-sync-design.md` (read its "Revisions after co-review" section) and
  `docs/superpowers/specs/2026-11-30-account-design.md`.
- Wire protocol for the Swift client: [`PROTOCOL.md`](PROTOCOL.md).
- Intended host: `https://sync.browsa.app` (`wss://sync.browsa.app/v1/sync`). **Not deployed.** Deploying needs
  Josh's go, a Clerk production instance on `clerk.browsa.app`, and the secret below.

## How it fits together

| File | What it does |
|---|---|
| `src/index.ts` | The Worker. Verifies the Clerk token before anything reaches a Durable Object, then sends the request to the object named by the token's `sub`. Also handles `DELETE /v1/account`. |
| `src/auth.ts` | Token verification with `jose`: signature from `CLERK_JWKS_URL`, pinned issuer, 5 minutes of clock tolerance, `azp` checked when present. Never logs tokens. |
| `src/user-sync.ts` | `UserSync`, the Durable Object (PartyServer, hibernating WebSockets). Messages, catch-up pages, broadcasts, socket life, the alarm, account wipe. |
| `src/store.ts` | The SQLite schema and every merge and repair rule, as synchronous code. |
| `src/protocol.ts` | Message shapes, limits, close codes, input validation. |
| `test/` | Vitest tests that run inside workerd and drive fake devices over real WebSockets. |

## Running the tests

```sh
cd sync
npm install
npm run typecheck
npm test
```

`npm test` runs `vitest run --max-workers=1 --no-isolate`. The two flags are required: the Cloudflare Vitest
plugin does not support WebSockets to Durable Objects with per-file storage isolation. Test files therefore
share storage, and every test uses its own user id.

Tests need no network and no Clerk account. `test/helpers.ts` signs tokens with a key made only for the tests
(`test/fixtures/test-key.ts`) and stubs `fetch` so the JWKS URL returns that key's public half and the Clerk
Backend API answers as each test needs. Production code has no test switch: the Worker fetches its key set
from `CLERK_JWKS_URL` exactly as it would in production.

The tests use `@cloudflare/vitest-plugin`, which is the current name of `@cloudflare/vitest-pool-workers`.

## Running it locally

```sh
cd sync
npx wrangler dev
```

This serves the Worker on `http://localhost:8787` with a local Durable Object (stored under `.wrangler/`,
which is ignored by git). `GET /v1/health` answers without a token. Everything else needs a real Clerk session
token from the instance named in `CLERK_ISSUER`, so for local work against Clerk's development instance put
overrides in `sync/.dev.vars` (ignored by git, never committed):

```sh
CLERK_ISSUER=https://<your-dev-instance>.clerk.accounts.dev
CLERK_JWKS_URL=https://<your-dev-instance>.clerk.accounts.dev/.well-known/jwks.json
CLERK_AUTHORIZED_PARTIES=
CLERK_SECRET_KEY=sk_test_...   # only needed to try account deletion
```

There is deliberately no "skip auth on localhost" setting.

## Configuration

Non-secret values are `vars` in `wrangler.jsonc`:

| Name | Production value | Meaning |
|---|---|---|
| `CLERK_ISSUER` | `https://clerk.browsa.app` | Tokens must carry exactly this `iss`. Pinned per environment. |
| `CLERK_JWKS_URL` | `https://clerk.browsa.app/.well-known/jwks.json` | Clerk's published keys for that issuer. |
| `CLERK_AUTHORIZED_PARTIES` | empty | Comma-separated. A token that carries `azp` must name one of these; a token without `azp` is accepted (as Clerk's own verifier does). **Check before deploying** what `azp`, if any, the clerk-ios SDK's tokens carry for Browsa and Browsa Dev, and list it. With the list empty, any token that has an `azp` is refused. |
| `CLERK_API_URL` | `https://api.clerk.com` | Clerk Backend API, used only to delete the user. |

Secret, set with `wrangler secret put` and never written into the repository:

| Name | Meaning |
|---|---|
| `CLERK_SECRET_KEY` | Clerk secret key (`sk_live_...`) of the production instance. Used only for `DELETE /v1/users/{id}` during account deletion. Without it, account deletion answers `503` and changes nothing. |

## What the server stores

Per user, in the Durable Object's SQLite: every synced record in full (page addresses and titles included),
history rows (address, title, visit count, last visit time), clear-history markers, the ids of changes already
applied (90 days), and tombstones for deleted records (their place only, 90 days). Nothing is encrypted end to
end; the privacy page has to say so. Account deletion removes all of it and leaves only a "deleted" mark so the
user id can never be filled again.
