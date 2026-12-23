# The Browsa account

An optional account, used only so Sync knows which devices belong to one person. Off by default, never shown
in onboarding, and found only in Settings › Sync. Design: `docs/superpowers/specs/2026-11-30-account-design.md`;
plan and decisions: `docs/superpowers/plans/2026-12-01-account.md`.

## Where the code is

- `Packages/BrowserKit/Sources/Account`: the shared logic, tested in `Tests/AccountTests` against a fake Clerk.
  - `AccountManager`: whether this device has an account, tokens, sign out, delete account.
  - `SignInFlow`, `AccountDeletion`: the logic behind the sign-in and delete-account sheets.
  - `SignInPresence`: what the device remembers (none, signed in as a user and email, chose to sign out).
  - `AccountBackend`: the protocol Clerk sits behind. `ClerkBackend` is the only file that imports Clerk
    (clerk-ios 1.7.3, `ClerkKit`).
  - `RequestGuard`, `GuardedHTTP`: a session token only ever goes to the sync host, and a redirect elsewhere
    drops it.
  - `AccountSelfCheck`, `TokenClaims`: the debug self-check below.
- `Mac/Sources/Views/SyncSettings.swift` and `App/Sources/Shell/SyncSettingsView.swift`: each app's views.

## Configuration

Two build settings in `project.yml`, copied into each app's Info.plist (`BrowsaClerkPublishableKey`,
`BrowsaSyncServerURL`):

| Build | `BROWSA_CLERK_PUBLISHABLE_KEY` | `BROWSA_SYNC_SERVER_URL` |
|---|---|---|
| Release, and Debug (Browsa Dev on Mac; the iOS app's Debug) | Clerk's production instance on `clerk.browsa.app` (`pk_live_…`) | `https://sync.browsa.app` |
| Throwaway testing, only when added by hand | Clerk's development instance (`pk_test_YWNjZXB0ZWQtbG9uZ2hvcm4tMzc2Mi5jbGVyay5hY2NvdW50cy5kZXYk`) | `https://browsa-sync-staging.joshua-orr.workers.dev` |

Since 20 Dec 2026 Debug builds use the production account and server, so the public app and dev builds share
one sign-in and one set of synced data (Josh asked for this after the iOS Debug build couldn't use his real
account). The cost: a bug in a dev build's sync code reaches real data. For a risky sync change, put the
throwaway pair back as a `Debug` config in `project.yml` on that branch only, and never merge it. Both bundle
IDs (`com.orriginal.browsa` and `com.orriginal.browsa.dev`, team `UAU4449Y7J`) are registered as native apps on
both Clerk instances, and the production server already takes the public apps' tokens, so no Clerk or server
change was needed.

Empty or malformed values make Sync unavailable, and then there is no trace of it: no Sync pane on the Mac,
no Sync row in iOS Settings, no self-check. Release builds had empty values until 2 Dec 2026, when Clerk's
production instance and the production sync server went live and Josh gave the go; from the next release of
each app, Settings has Sync. Nothing built against the development instance may ship, and no data from it is
kept: production accounts are separate from the development ones used in testing.

To turn Sync off again in releases, empty the two Release values; signed-in devices then show no Sync and keep
everything they have.

Three guards keep the development instance out of a release:

- Release's settings name the production instance and server only.
- Outside Debug builds (each app passes its own `#if DEBUG` as `allowsDevelopment`), `AccountConfiguration`
  refuses a `pk_test_` key, any key whose instance is on `accounts.dev` (the key carries the instance's host in
  base64), a sync host with `staging` in its name, and plain `http`. Sync is then unavailable.
- `tools/release-mac.sh` already checks the archived Info.plist (bundle ID, updates on); it now also stops if
  the key starts with `pk_test_` or the sync URL contains `staging`. There is no iOS release script yet.

### Why `Package.resolved` sometimes gains a Sparkle pin

`Packages/BrowserKit/Package.resolved` holds the package's own pins (clerk-ios 1.7.3 and the two packages its
manifest names) for `swift test`. When Xcode builds the apps it resolves every package in the generated
project, Sparkle included, and writes that whole set into the local package's resolved file because one
exists. Sparkle isn't a BrowserKit dependency, so don't commit that change: `git checkout
Packages/BrowserKit/Package.resolved` after an Xcode build. (Only `ClerkKit` is linked into the apps; Nuke and
PhoneNumberKit are named by clerk-ios's manifest for `ClerkKitUI` but are never built. In a Debug Mac build
Clerk adds `ClerkKit.o` and a 336 KB resource bundle.)

## Rules the code keeps

- A signed-out Browsa never starts Clerk and makes no request to it. Clerk starts at launch only when the
  device has an account, or when the sign-in form opens.
- "Signed in" comes from `SignInPresence`, not from Clerk at that moment. Offline never signs anyone out.
- The pane tells apart: signed out by choice, sign-in ended on its own (session lost: "Sign In Again"), and
  can't reach the server (still signed in).
- `AccountManager.token()` asks Clerk every call (for a token with at least 30 seconds left) and never keeps or
  logs one. For `SyncClient`, the app wires `account.tokenProvider { SyncClient.SessionLost() }`.
- Deleting the account: a confirmation naming what goes, a fresh email code (Clerk session re-verification),
  then `DELETE /v1/account` with a token straight from Clerk's server. Success only on `200`.
- On `502` the data is gone and the server is still deleting the Clerk user (it retries by itself). From then on
  the device behaves as deleted for sync, as the server does (it answers `410` for that user for ever): the
  presence becomes `deletionPending`, there is no token (the sync client is told the session is lost, so
  nothing is uploaded), no sign-in form and no second delete. The pane says the data is deleted and the account
  is being removed, and offers only Try Again (asks the server again with a fresh token; no new code) and Sign
  Out (forgets the account). When Clerk no longer has the user, at launch or on Try Again, the device forgets
  the account. This stops the trap where the deleted user's session would later look "lost" and Sign In Again
  would make a new account and, once sync is wired, fill it with this device's data.
- If deleting fails after the code was accepted (the network dropped), the sheet asks for a new code: Clerk
  won't take a used one.

## For the stage that wires `SyncClient`

Done: see `docs/sync.md`. The notes below are how it was done (the coordinator compares the account's user id
with the one its client was made for, and makes a fresh sync state for another account).

- Signing in again as a different address keeps the device "signed in" but changes the user id
  (`AccountManager.didSignIn`). Compare `presence.userID` before and after, and on a change call
  `SyncState.switchAccount`, or one account's shadow is applied to another.
- `deletionPending` must stop sync for good for that account; `tokenProvider` already reports it as a lost
  session.

## Self-check (Debug builds only)

Answers two open questions: does a Clerk session survive a relaunch of the unsandboxed Developer ID Mac build
(`com.orriginal.browsa.dev`), and do clerk-ios session tokens carry `azp`? The report never contains the token,
the user id or the email address.

It runs only in a Debug build that can sign in, and never starts Clerk on a device without an account (it says
so instead). Its verdict comes from Clerk's server after the relaunch ("Clerk's server: reached; session
present"), not from the device-copy line, in case clerk-ios loads its copy late; offline it gives no verdict.

- **Mac (Browsa Dev):** Help › Account Self-Check shows the report and copies it. Or launch with
  `BROWSA_ACCOUNT_CHECK=1` in the environment (report on standard error), or `BROWSA_ACCOUNT_CHECK=/path/report.txt`
  to also write it to a file.
- **iOS (Debug):** launch with the argument `-BrowsaAccountCheck` and read the console, for example
  `xcrun simctl launch --console booted <bundle id> -BrowsaAccountCheck` for a simulator build.

## Test script: what only a real sign-in can settle

In this order (from the account co-review):

1. **Mac keychain survival** (the design's spike). Browsa Dev: sign in, quit, relaunch, run the self-check.
   Want "Clerk's server: reached; session present". Note any keychain prompt, then rebuild and relaunch to see
   whether a changed signature prompts again or loses the session.
2. **`azp`** in the same report. If "present", its value must go into `CLERK_AUTHORIZED_PARTIES` on staging or
   every request is refused with 403.
3. **The staging server accepts the token**: `GET /v1/sync` upgrade succeeds with a token from this build.
4. **The three states, with the network off**: launch signed in and offline (still signed in, and does "can't
   reach the server" appear?); sign out offline, relaunch, open the form online (the old session is ended
   first); revoke the session in Clerk's dashboard, then use the app (it must say the sign-in ended, not signed
   out).
5. **Sign-up with a new address** completes with only an email code (the Clerk instance must not require a name
   or password), and a wrong or expired code gives a plain message.
6. **`session_exists`**: with a session left in the keychain, sign in as the same and as another address.
7. **Delete Account end to end**: the re-verification calls work on this Clerk instance, the token then carries
   a fresh `fva`, the server answers 200, the Clerk user is gone, and the same address can sign up again as a
   new user. Then once with the staging Clerk secret removed, to see the 502 path (the pane must say the account
   is being removed and offer only Try Again and Sign Out).
8. **iOS**, in whatever way Josh allows it to run: 1 to 7 again on a simulator, plus the email code arriving as
   a one-time-code suggestion above the keyboard.

## Open, for Josh

- **The passkey entitlement request says "no accounts".** When Apple's passkey entitlement for websites is
  requested (docs/mac-releases.md, "Passkeys for websites"), the request's wording should say Browsa has an
  optional account (Settings › Sync, email-code sign-in), not that it has none: the account design predates
  the request draft, and Apple's reviewers read what the request claims.
- **The server doesn't check the fresh code.** The app re-verifies before deleting, but `DELETE /v1/account`
  accepts any valid token. Clerk puts the age of the last verification in the token (`fva`); the server could
  refuse a delete unless its first value is a few minutes or less, which would protect against a stolen token
  and not just a mis-tap. Not done here: it is a server change, and what `fva` holds after re-verification needs
  a real sign-in (test 7) first.
- **A sign-out made offline** leaves Clerk's session in the keychain, listed as active for that user, until the
  sign-in form next opens. Retrying at the next launch would finish it, but that is a Clerk request from a
  signed-out app, against the "no request" promise. Left as is.
- **App Store, once Sync is on for iOS**: App Store Connect's privacy answers must add email address and
  browsing history as data linked to the user, and the privacy page must say the server can read what it
  stores (the in-app wording already does). Deletion is in the app and there is no sign-in wall.
