# browsa-sync

The server for Browsa Sync: a Cloudflare Worker with one Durable Object per signed-in user. It keeps a user's
Spaces, tabs, folders, favourites, saved sites, settings and history, and passes changes between their devices.

- Design: `docs/superpowers/specs/2026-11-30-sync-design.md` (read its "Revisions after co-review" section) and
  `docs/superpowers/specs/2026-11-30-account-design.md`.
- Wire protocol for the Swift client: [`PROTOCOL.md`](PROTOCOL.md).
- Production: the Worker `browsa-sync` at `https://sync.browsa.app` (`wss://sync.browsa.app/v1/sync`), against
  Clerk's production instance on `clerk.browsa.app`. First deployed 2 Dec 2026. Each deploy needs Josh's go.
- Staging: the Worker `browsa-sync-staging` (`env.staging` in `wrangler.jsonc`), on workers.dev only, against
  Clerk's development instance. Deployed since 1 Dec 2026; Browsa Dev and Debug builds use it.

## How it fits together

| File | What it does |
|---|---|
| `src/index.ts` | The Worker. Verifies the Clerk token before anything reaches a Durable Object, then sends the request to the object named by the token's `sub`. Also handles `DELETE /v1/account`. |
| `src/auth.ts` | Token verification with `jose`: signature from `CLERK_JWKS_URL`, pinned issuer, 5 minutes of clock tolerance, `azp` checked when present. Never logs tokens. |
| `src/user-sync.ts` | `UserSync`, the Durable Object (PartyServer, hibernating WebSockets). Messages, catch-up pages, broadcasts, socket life, the alarm, account wipe. |
| `src/store.ts` | The SQLite schema and every merge and repair rule, as synchronous code. |
| `src/protocol.ts` | Message shapes, limits, quotas, close codes, input validation. |
| `src/positions.ts` | Makes position strings when the server repairs an order (a deleted folder's children). |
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

### Lower limits for a local run

To try the limits by hand without waiting for 2,000 changes, pass lower values in the `TEST_LIMITS` var:

```sh
npx wrangler dev --var TEST_LIMITS:'{"pushRate":{"capacity":5,"refillPerSecond":1},"quotas":{"sockets":2,"records":{"tab":10}}}'
```

Same shape as `PUSH_RATE` and `QUOTAS` in `src/protocol.ts`; any field can be left out. It is read by
`testLimits()` in `src/user-sync.ts`, which ignores it entirely when the issuer is the production one
(`https://clerk.browsa.app`), and which can only **lower** a limit: a larger, negative or non-number value keeps
the default. So it cannot weaken production even if it were set by mistake. Use it with a `.dev.vars` that
points at the development Clerk instance.

## Staging

`wrangler.jsonc` has an `env.staging` block: its own Worker name (`browsa-sync-staging`), so its own Durable
Object namespace and storage; the development Clerk instance
(`https://accepted-longhorn-3762.clerk.accounts.dev` and its `/.well-known/jwks.json`); no custom domain
(workers.dev only). Production settings stay pointed at `clerk.browsa.app`.

When Josh says go (not before), from `sync/`:

```sh
npx wrangler secret put CLERK_SECRET_KEY --env staging   # the development instance's sk_test_... key
npx wrangler deploy --env staging
```

Always pass `--env staging` or `--env=""` explicitly: a bare `wrangler deploy` targets production.
`npx wrangler deploy --dry-run --env staging` checks the configuration without uploading anything.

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

## Limits

Per user, generous for one person's browser (the full table is in `PROTOCOL.md`, section 12): 32 open sockets
(another closes the oldest with code 4004); changes at 20 a second per socket with bursts of 2,000, counted per
change and per history entry, the seed that fills an empty account free (more get `rate_limited`); records by
kind (Spaces 1,000, tabs 100,000, folders 20,000, favourites 10,000, saved sites 50,000, settings 1,000, live and
deleted); 500,000 history rows; 100,000 remove-history markers; 1 GiB of stored data; remembered change ids for
90 days and at most 500,000. Going over a storage limit rejects the change with reason `quota`. The numbers are
in `src/protocol.ts` (`QUOTAS`, `PUSH_RATE`). Row counts for the caps are kept in the `meta` table and adjusted
as rows come and go (rebuilt with one count if missing), so a check never counts a table.

## What the server stores

Per user, in the Durable Object's SQLite: every synced record in full (page addresses and titles included),
history rows (address, title, visit count, last visit time), clear-history markers, the ids of changes already
applied (90 days), and tombstones for deleted records (their place only, 90 days). Nothing is encrypted end to
end; the privacy page has to say so.

Account deletion drops every one of those tables. What remains in the object afterwards is exactly: one
`account_deleted` row (the time of deletion, the Clerk user id, and the state of the Clerk deletion: when it
succeeded, how many attempts, when the next one is due), PartyServer's own record of the object's name, and,
until the Clerk user is deleted, an alarm for the next retry. That row is what refuses every later connection
and write for the user id; it holds no token and no browsing data. The Clerk secret key is read from the
Worker's configuration at each attempt and is never stored in the object.
