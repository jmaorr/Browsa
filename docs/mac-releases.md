# Mac releases

Browsa for Mac ships outside the App Store: Developer ID signed, notarised by Apple, and kept up to
date in the app by [Sparkle](https://sparkle-project.org).

## Launch checklist (1.0)

In this order, so nothing points at a page that isn't there yet:

1. **Deploy the website** from main (`wrangler deploy` in `website/`). This makes live, for the
   first time: `/mac/`, `/mac/developers/`, `/download/` (and `/download/mac`, `/download/ios`),
   the `/mac/appcast.xml` and `/mac/releases/` routes, and **`/demo/`**, Supper.
2. **Check Supper** at https://browsa.app/demo/: the page loads with all eight photos, and the
   browser console shows no Content-Security-Policy errors. Browsa's Watch a Demo and the Try it
   prompt use this address in every build (SpikeBrowsa too); they only fall back to the copy in the
   app bundle while it can't be reached. Keep `website/public/demo/` and `Mac/Resources/Demo/`
   the same.
3. `tools/release-mac.sh 1.0`
4. `tools/publish-mac.sh 1.0`

## Before shipping the 1Password desktop-app unlock

**Release blocker.** The extension work on `claude/project-thread-himevy` (PR #105) lets 1Password's extension unlock
through the 1Password Mac app, but only after the user adds Browsa in 1Password › Settings › Browser › Add Browser.
Don't release it without the onboarding for that step:

- Detect the refusal: the 1Password helper's reply `BrowserVerificationFailed` with `UnknownBrowser`, seen as it passes
  through `ExtensionNativeHosts`, triggers the guidance. A successful connection dismisses it.
- A card for that moment: "In 1Password, open Settings › Browser › Add Browser and choose Browsa", with a button that
  opens 1Password, and a short clip of the steps.
- New users: a step in the welcome flow when the 1Password app is installed.
- Existing users: the same card on the first refusal after updating, plus a What's New line.
- Releases are Developer ID signed, which 1Password requires; an Apple Development build is always refused.
- Ask 1Password to list Browsa as a known browser (draft in ~/Developer/Browsa/outreach), which would remove the step.

## Release checklist

Every release, in this order. Each step ends with something to look at, so a miss shows before the next
step. The sections below explain each tool. Merging, building, publishing and deploying each need Josh's go.

**Before building**

1. Write `docs/release-notes/mac/<version>.md` and the draft What's New entries, and merge them. If a fix
   lands after the notes were written, add its line to both before you build.
2. Run `tools/youtube-ad-check/run.sh`. Every case but the known ones should pass. A new failure is fixed, or
   named in the conversation, before the build.
3. Check Xcode is signed in: Xcode › Settings › Accounts shows the Apple account on team UAU4449Y7J. The
   sign-in expires without warning, and the build only finds out at the notary step, several minutes in.
4. Check both WebKit builds exist and are the ones you mean to ship (`WebKitBuild-release-26.0` and
   `-27.0`; see the WebKit section).

**Building**

5. Run `tools/release-mac.sh` with `BROWSA_BUNDLE_WEBKIT` set, from the Terminal panel or a terminal of
   your own. A sandboxed shell can't reach Xcode's account. Don't pipe the output through `tail` alone and
   trust the exit code: read the last lines.
6. Look for all of these at the end: `release checks passed`, a `WebKit-26` and a `WebKit-27` line with
   the patch you expect, `Gatekeeper: … accepted source=Notarized Developer ID`, and
   `==> Browsa <version> (<build>, <commit>) is ready`. The commit is the one you meant to release.
7. Open `~/Developer/Browsa/releases/mac/appcast.xml`: the first item is this version and has a
   `<description>` holding the notes. The script stops if it doesn't, but read them once: this is what
   every user sees.

**Publishing**

8. Run `tools/publish-mac.sh <version>`. It ends by checking that browsa.app serves the same appcast and
   that the zip and both DMGs load.
9. In an installed copy of the last release, choose Check for Updates: the window offers this version and
   shows the notes. Josh does this in his own Browsa; say so if nobody has.

**After publishing**

10. Open the follow-up pull request: date the What's New entries and take off `draft: true`, rebuild
    `website/public/whats-new/index.html`, and update `docs/features.md` (the current release, and every
    "not yet released" row), `website/public/llms.txt` and the table in `docs/release-notes/mac/README.md`.
11. After it merges, deploy the website from a checkout that is at `origin/main` with nothing changed
    (`git status` is clean, `git log -1` is the merge). The main checkout can be behind.
12. Look at the live site: the new entries are on `/whats-new/`, their clips play, and `/llms.txt` names
    the new version.
13. Clear up: `tools/dev.sh done` in each merged worktree, and anything left in Browsa Dev from testing.

What went wrong in 1.4.1, and which step now catches it: the notary step failed because Xcode had been
signed out (3); the first attempt ran in a sandboxed shell, which hid that cause (5); and the update went
out with no release notes, because the script read them from the main checkout's files while that checkout
was still on the 1.4 commit (7, and the script now reads them from the commit it builds).

## Making a release

Before you make one, run `tools/youtube-ad-check/run.sh` ([README](../tools/youtube-ad-check/README.md)):
every case but the known one should pass, or YouTube has changed how it serves ads.

```sh
tools/release-mac.sh 1.0.1              # from origin/main
tools/release-mac.sh 1.0.1 <git-ref>    # any branch, tag or commit
```

The script builds a clean export of the ref, then:

1. Archives the Release configuration with `MARKETING_VERSION` set to the version you give,
   `CURRENT_PROJECT_VERSION` set to the commit count (Sparkle needs it to grow every release),
   and `BROWSA_UPDATES=YES`.
2. Signs it with Developer ID and sends it to Apple's notary service, both through the Xcode
   account (team UAU4449Y7J). Xcode uses a cloud-managed Developer ID certificate, so nothing
   has to be in the keychain, and no app-specific password or notarytool profile is needed.
3. Waits for notarisation, staples the ticket and checks Gatekeeper accepts the app.
4. Zips it into `~/Developer/Browsa/releases/mac` (or `BROWSA_RELEASES_DIR`) for Sparkle.
5. Makes the drag-to-Applications DMG for first downloads in `dmg/` underneath, as
   `Browsa-<version>.dmg` and a copy called `Browsa.dmg`, which is always the newest. The window
   art is `Mac/Distribution/dmg-background.tiff` (600×360 pt, @1x and @2x in one file), adapted
   from the Toolkit app's. It needs `brew install create-dmg`, and the first run asks to let the
   terminal control Finder. The DMG itself isn't signed or notarised; the app inside is, with
   its ticket stapled, which is what Gatekeeper checks.
6. Runs Sparkle's `generate_appcast`, which signs the zip with the EdDSA key, makes delta updates
   from the previous zips, and rewrites `appcast.xml`.

It publishes nothing. Release notes go in `docs/release-notes/mac/<version>.md`; Sparkle shows them in
its update window. The script reads them from the commit it builds, not from the files in this checkout,
and stops before building if that commit has none (a `--local` build doesn't need them). Write and merge
them before you run the script: [docs/release-notes/mac/README.md](release-notes/mac/README.md)
has the template, the tone, and `tools/mac-changelog.sh` to list what changed since the last release.

Keep the old zips in the releases folder. `generate_appcast` reads them all to build the appcast's
history and the delta updates.

## Browsa's WebKit inside the app (opt-in)

Browsa's call audio (the Browsa Audio Engine) lives in its own WebKit build. A release carries it only when
asked; without `BROWSA_BUNDLE_WEBKIT` the app is exactly as before and uses Apple's WebKit everywhere. The
details and the reasoning are in `Spike/CallAudio/webkit/BUNDLING.md`. (The Chromium call tabs are gone,
1954f68: the app carries no CEF.)

1. A clean WebKit source tree at `Spike/CallAudio/webkit/WEBKIT_COMMIT` (upstream WebKit plus Browsa's own
   fixes; `Spike/CallAudio/webkit/prepare-webkit-tree.sh <tree>` makes one from a fresh clone), with `webkit.patch` applied and
   the two headers from `Spike/CallAudio/core` copied in (that folder's README), and **without**
   `BrowsaCallAudioRecording.h`, so no call recording code is compiled in. For example a worktree:
   `git -C ~/Developer/Browsa/webkit/source worktree add --detach ~/Developer/Browsa/webkit/release <commit>`.
   The tree for 1.5 is `~/Developer/Browsa/webkit/update-2026-12` (a separate clone). `webkit/release` is still the
   engine 1.4.x ships, and it no longer matches `WEBKIT_COMMIT`: build it only from a 1.4 checkout.
   Which of Apple's security fixes the base has is in `Spike/CallAudio/webkit/SECURITY.md`.
2. One release WebKit per macOS major (about an hour and 30 GB each, Apple silicon only):

   ```sh
   Spike/CallAudio/webkit/build-release-webkit.sh ~/Developer/Browsa/webkit/update-2026-12 26
   Spike/CallAudio/webkit/build-release-webkit.sh ~/Developer/Browsa/webkit/update-2026-12 27
   ```

   Each lands in `<tree>/WebKitBuild-release-<major>.0/Release`, targets `<major>.0`, is checked for the
   right minimum macOS and for having no dump code, and is labelled `release <major>.0 …`.
3. Release with them:

   ```sh
   BROWSA_BUNDLE_WEBKIT="26=$HOME/Developer/Browsa/webkit/update-2026-12/WebKitBuild-release-26.0/Release 27=$HOME/Developer/Browsa/webkit/update-2026-12/WebKitBuild-release-27.0/Release" \
     tools/release-mac.sh --local 1.1 origin/main     # first: local only, nothing sent to Apple
   BROWSA_BUNDLE_WEBKIT="…same…" tools/release-mac.sh 1.1 origin/main
   ```

After archiving, `tools/mac-bundle-webkit.sh` turns the archived app into: a small launcher as
`Contents/MacOS/Browsa` that picks, before anything loads, `Browsa-webkit-<major>` (the app, arm64, pointed
at `Contents/Frameworks/WebKit-<major>` by load commands in the signed executable) when this macOS major has a
bundled WebKit, or `Browsa-system` (Apple's WebKit) otherwise: another major, an Intel Mac, or the engine
switched off in Settings. Each WebKit is stripped; its dSYMs go into the archive. Every executable keeps the
app's identity, entitlements and Hardened Runtime, with no exception entitlement; only WebKit's WebContent
service may JIT. It refuses a WebKit with the dump compiled in, and an app with call recording or local-only
entitlements. Then the export re-signs everything with Developer ID as before.

`tools/mac-check-release.sh <app>` checks the result (the release runs it on every release, bundled or not):
signature, Developer ID on every executable, Hardened Runtime, entitlements, no call recording, no Chromium,
and each bundled WebKit's executable and label.

`--local` stops after the Developer ID export to disk (the cloud-managed certificate signs it; nothing goes to
the notary service), checks it and zips it in `~/Library/Caches/com.orriginal.browsa.release-local`. Gatekeeper
rejects that copy as "Unnotarized Developer ID", which is expected.

Still to do before shipping it: the first notarisation of a bundled app (does the notary service accept it, and
does the WebContent service keep its JIT entitlement after Apple's checks), and runs on a Mac on macOS 26.0 and on
macOS 27. Each major adds about 57 MB to the download.

## Passkeys for websites

A page's passkey or security-key sign-in (WebAuthn) only works in WKWebView when the app carries Apple's managed
`com.apple.developer.web-browser.public-key-credential` entitlement — the system's authentication service checks for
it on every request for a site that isn't the app's own (`docs/features.md`, Passkeys). Apple grants it on request,
per team, only to apps that are genuinely browsers; the build can't take it early and must not ship it half-done:
**with the entitlement but without the provisioning profile that provisions it, macOS refuses to launch the app.**

1. **Request it** (Account Holder role): <https://developer.apple.com/contact/request/macos-browsers-passkeys/>.
   Apple's published criteria — declare the `http`/`https` URL schemes in Info.plist, offer a URL field, search or
   bookmarks on launch, and navigate directly to a destination when handed an `http(s)` URL — describe Browsa
   already. If the request text says Browsa has no accounts, refresh that: the optional Sync account has existed
   since 2 Dec 2026 (`docs/account.md`).
2. **After the grant**, the capability appears under the team. Create a *Developer ID Application* provisioning
   profile for `com.orriginal.browsa` with the capability and download it (a `.provisionprofile`).
3. **Release with it**:
   ```sh
   BROWSA_PASSKEYS=1 BROWSA_PASSKEY_PROFILE=<profile>.provisionprofile tools/release-mac.sh <version>
   ```
   The build then says `BrowsaHasBrowserEntitlement` in its Info.plist (so the engine reports the passkeys
   capability, `WebKitEngine.swift`), and `tools/mac-passkeys.sh` signs the entitlement onto every executable —
   including the bundled-WebKit launchers, the processes that actually run pages — and embeds the profile as
   `Contents/embedded.provisionprofile`. It runs before the WebKit bundling, which copies the app's entitlements
   onto the executables it makes. `tools/mac-check-release.sh` then refuses a release where the entitlement, the
   profile and the Info.plist flag disagree.

Without `BROWSA_PASSKEYS=1` nothing changes: the app is signed without the entitlement, WebAuthn stays off for
sites (they fall back to passwords and codes, as today), and 1Password's extension keeps doing passkeys on its own
(`docs/web-extensions.md`).

Still to do before shipping it: the first granted release end to end — that the Developer ID export keeps the
entitlement and the embedded profile, that the notary service accepts the app, and passkeys seen working on
webauthn.io, github.com and google.com, plus a security key over USB and a passkey on a phone nearby (the Bluetooth
usage description is already in the Info.plist).

## Which builds update themselves

Only builds from `release-mac.sh`. The `BrowsaUpdates` Info.plist key is `NO` everywhere else,
so Xcode runs ("Browsa Dev") and `tools/install-mac.sh` builds never start Sparkle and never swap
themselves for a release. With updates on, the app menu has **Check for Updates…** and
Settings > General has the two automatic-update switches. Everything else is Sparkle's own
standard windows.

## Testing an update

The feed URL is the `BROWSA_FEED_URL` build setting, so a test can point Sparkle somewhere else.
Build two versions under a throwaway bundle ID (so they never touch the real app's data), serve a
feed locally and update one to the other:

```sh
xcodebuild … archive MARKETING_VERSION=0.0.1 CURRENT_PROJECT_VERSION=1000 BROWSA_UPDATES=YES \
  PRODUCT_BUNDLE_IDENTIFIER=com.orriginal.browsa.updatetest BROWSA_APP_NAME="Browsa Update Test" \
  BROWSA_FEED_URL=http://127.0.0.1:8798/appcast.xml
```

(and 0.0.2 / 1001 the same way), export both with Developer ID, zip 0.0.2 into a folder, run
`generate_appcast --download-url-prefix http://127.0.0.1:8798/` on it and serve it with
`python3 -m http.server 8798 --bind 127.0.0.1`. Last run 2026-11-09: 0.0.1 offered 0.0.2,
downloaded it on Install Update, and relaunched as 0.0.2 with its signature intact.

## The signing key

Sparkle's EdDSA private key lives in the login keychain of the Mac that makes releases (service
`https://sparkle-project.org`, account `ed25519`). Its public half is `SUPublicEDKey` in `project.yml`.
Without the private key, no installed copy will accept another update, so keep a backup:

```sh
"$HOME/Library/Caches/com.orriginal.browsa.release/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys" -x browsa-sparkle-key.txt
```

and store that file in 1Password, then delete it.

## Publishing

```sh
tools/publish-mac.sh 1.0.1
```

uploads the release to the `browsa-releases` R2 bucket, under `mac/`. The website Worker
(`website/src/index.js`, binding `RELEASES`) serves it:

- `https://browsa.app/mac/appcast.xml`: the Sparkle feed, revalidated on every request.
- `https://browsa.app/mac/releases/<file>`: zips, deltas and DMGs. Versioned files are cached
  for a year, since they never change.
- `https://browsa.app/mac/releases/Browsa.dmg`: always the newest build, cached for an hour.
  Every Mac Download button on the site, and `/download/mac`, point here once it exists. Until
  the first release is published the buttons keep their "coming soon" state.

The script refuses an appcast whose entry for this version has no release notes. It uploads the zip,
deltas and DMGs first and the appcast last, so the appcast never points at a file that isn't there, then
checks that browsa.app serves that appcast and that the zip and both DMGs load. Publishing doesn't need a site deploy. Files stay in the
bucket, so an older version can still be downloaded by its versioned name.
