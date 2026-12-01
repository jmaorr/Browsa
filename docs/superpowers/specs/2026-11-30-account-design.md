# Browsa account: optional sign-in with Clerk, on Mac and iOS

Date: 30 November 2026. Status: agreed with Josh in conversation.

## Why

Sync between devices (see `2026-11-30-sync-design.md`) needs to know which devices belong to the same person.
That is the only reason Browsa gets an account. Browsa has had no accounts until now, and its privacy page says
so, so the account is optional, off by default, and invisible to anyone who doesn't turn Sync on.

## Goals

- Sign in with an email address and a one-time code, on Mac and iOS, with the same flow code.
- A signed-out Browsa behaves exactly as it does today. It makes no request to Clerk.
- Staying signed in across launches, offline launches included.
- Delete the account from inside the app.

## Not goals

- Passwords, Sign in with Apple, Google or any other provider.
- Showing the account during onboarding. It lives in Settings › Sync only.
- Organisations, teams, billing.

## What would make this a failure

- Someone who never turns Sync on can tell that accounts exist: a prompt, a network call, a slower launch.
- A signed-in user is treated as signed out because they launched offline.
- User IDs have to be migrated later because development happened on a different Clerk instance from the one
  that ships.

## Decisions

### Clerk set-up

- One Clerk application, "Browsa". Sign-in method: email code only. Password and social sign-in off.
- The shipped apps use the production instance on `clerk.browsa.app`. Clerk also makes a development instance
  with every application; Browsa Dev may use it until the production instance's DNS is in place, but nothing
  built against the development instance is released, and no data from it is kept. The publishable key comes
  from build settings (`project.yml`, per configuration), never a literal in Swift.
- Native applications registered for `com.orriginal.browsa` and `com.orriginal.browsa.dev`.

### The sign-in flow

- A native SwiftUI form on the clerk-ios SDK, ported from Writa's `AuthFlowManager`
  (`~/Developer/writa/Apple App/Writa/Shared/AuthUtilities.swift`) and `AuthManager`. No browser, no redirect,
  no URL scheme.
- Steps: enter email, receive a code, enter the code. A new email address becomes a new account in the same
  flow.
- Shared code lives in a new `BrowserKit` target, `Account`, used by both apps. Each app has its own views.

### Rules taken from mistakes in the sibling projects

- Fall back from sign-in to sign-up only on Clerk's `form_identifier_not_found`. Any other error is shown.
- If Clerk reports `session_exists`, carry on only when the typed email belongs to that session's user;
  otherwise say who is already signed in on this device.
- Whether this device has an account is recorded locally (a small `SignInPresence` value: none, signed in as
  user X, chose to sign out). The app decides "signed in" from that, not from Clerk's state at that moment.
  Clerk failing to load, for example offline, never signs anyone out and never stops queued changes.
- Clerk is configured and loaded only when the device has an account or the user opens the sign-in form.
- Tell apart three cases and word them differently: the user chose to sign out; the session was lost (expired
  or revoked); Clerk could not be reached.
- Pass `Clerk.shared` into every sheet and window that hosts sign-in views.
- Never log a token or part of one. Tokens are only ever sent to Browsa's own sync host, and a redirect to any
  other host drops the header.
- Sign-out clears every per-account cache and the outbox of unsent changes (after offering to send them first
  if the device is online).

### Tokens

- The app asks Clerk for a fresh session token for each request and each WebSocket connection, and never
  reuses one captured earlier. Tokens last about a minute.
- The Worker verifies the token's signature against Clerk's published keys before anything else, with a few
  minutes of clock tolerance on expiry, and checks the authorised party.

### Deleting the account

- Settings › Sync › Delete Account, with a confirmation that names what goes: the account and everything
  stored for it on Browsa's server. Data on the device stays.
- The app calls the sync service, which deletes the user's stored data and then the Clerk user through Clerk's
  backend API. Both must succeed for the app to report success.

### One spike before the Mac work is trusted

Browsa for Mac is signed with Developer ID and is not sandboxed; Writa and Jambora are sandboxed. Confirm that a
Clerk session survives a relaunch in Browsa Dev (`com.orriginal.browsa.dev`) before building further on it.

## Words that change elsewhere

The privacy page, `docs/features.md`, the README's "not built yet" list and the passkey entitlement request all
say Browsa has no accounts. They change to: an optional account, only if you turn Sync on. The privacy page
also says what the server stores (see the sync design). Website deploys need Josh's go.

## Left to the builder

- The look of the sign-in sheet on each platform, in keeping with Settings.
- How `SignInPresence` is stored (UserDefaults is enough; it holds no secret).

## Calls made without Josh (for him to check)

- Browsa Dev may use Clerk's development instance until `clerk.browsa.app` exists.
- Sign-out offers to send unsent changes first.
