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
| Debug (Browsa Dev on Mac; the iOS app's Debug) | Clerk's development instance (`pk_test_…`) | `https://browsa-sync-staging.joshua-orr.workers.dev` |
| Release | empty | empty |

Empty or malformed values make Sync unavailable: the pane says "Sync is not available in this build of
Browsa." When Clerk's production instance on `clerk.browsa.app` exists, put its `pk_live_…` key and the
production sync server in the Release settings. Nothing built against the development instance may ship, and
no data from it is kept.

## Rules the code keeps

- A signed-out Browsa never starts Clerk and makes no request to it. Clerk starts at launch only when the
  device has an account, or when the sign-in form opens.
- "Signed in" comes from `SignInPresence`, not from Clerk at that moment. Offline never signs anyone out.
- The pane tells apart: signed out by choice, sign-in ended on its own (session lost: "Sign In Again"), and
  can't reach the server (still signed in).
- `AccountManager.token()` asks Clerk every call (for a token with at least 30 seconds left) and never keeps or
  logs one. For `SyncClient`, the app wires `account.tokenProvider { SyncClient.SessionLost() }`.
- Deleting the account: a confirmation naming what goes, a fresh email code (Clerk session re-verification),
  then `DELETE /v1/account` with a token straight from Clerk's server. Success only on `200`. On `502` the data
  is gone but the account isn't yet; the device stays signed in so it can try again.

## Self-check (Debug builds only)

Answers two open questions: does a Clerk session survive a relaunch of the unsandboxed Developer ID Mac build
(`com.orriginal.browsa.dev`), and do clerk-ios session tokens carry `azp`? The report never contains the token,
the user id or the email address.

- **Mac (Browsa Dev):** Help › Account Self-Check shows the report and copies it. Or launch with
  `BROWSA_ACCOUNT_CHECK=1` in the environment (report on standard error), or `BROWSA_ACCOUNT_CHECK=/path/report.txt`
  to also write it to a file.
- **iOS (Debug):** launch with the argument `-BrowsaAccountCheck` and read the console, for example
  `xcrun simctl launch --console booted <bundle id> -BrowsaAccountCheck` for a simulator build.

To answer the first question: sign in under Settings › Sync, quit, relaunch, and run the check. Look for
"Clerk session from the device copy at start, before any request: yes" and "verdict: the session survived the
relaunch". A rebuild that changes the app's signature may also make macOS ask for keychain access, since Clerk
keeps its session in the login keychain under the bundle ID; that is worth noting in the answer. For the second,
read the `token azp:` line ("absent", or "present" and its value). The server checks `azp` only when present.

## What only a real sign-in can confirm

The fake covers every branch of the logic. These need the real development instance:

- Email-code sign-in and sign-up as built, and the re-verification calls used by Delete Account
  (`Session.startVerification`, `sendEmailCode(emailAddressId:)`, `verifyWithEmailCode(code:)`).
- Which Clerk errors a revoked or expired session gives from the token call. The code checks any Clerk error by
  refreshing the client, so it doesn't depend on the exact code.
- Session persistence across relaunches on the Mac, and `azp` (the self-check).
- That the staging server accepts the token and answers `DELETE /v1/account` as `sync/PROTOCOL.md` says.
