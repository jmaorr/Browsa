# Chrome extensions on WebKit

Browsa runs extensions from the Chrome Web Store (and unpacked folders) through WebKit's
`WKWebExtensionController`. WebKit implements most of the extension platform, but extensions built
for Chrome hit a few gaps and two WebKit bugs that only show up in a third-party browser. Browsa
works around them without changing the extension's own files. With these in place, 1Password's
Chrome extension signs in, syncs, fills and does passkeys (tested 2026-11-09).

Where things are:

| What | File |
|---|---|
| Copying an extension and putting the compat script in front of its background | `Packages/BrowserKit/Sources/WebKitEngine/ExtensionCompat.swift` |
| The compat script itself | `Packages/BrowserKit/Sources/WebKitEngine/Resources/extension-compat.js` |
| Real WebSockets for service workers | `Packages/BrowserKit/Sources/WebKitEngine/ExtensionWebSockets.swift` |
| Keep-alive page, no-suspend setting, reserved native-messaging names | `Packages/BrowserKit/Sources/WebKitEngine/WebKitExtensions.swift` |

## The fixes, and why

1. **Missing Chrome APIs.** WebKit doesn't have `notifications`, `idle`, `management`, `privacy`,
   `downloads`, `offscreen`, `sidePanel`, `identity`, `storage.managed` and some events
   (`webNavigation.onCreatedNavigationTarget`, `webRequest.onAuthRequired`, …). Extensions that touch
   them at startup throw and their background never runs. The compat script adds them as plain
   objects: events that never fire, calls that answer the way a browser with nothing to report would,
   or reject with "isn't supported". **Never wrap `chrome`/`browser` in a Proxy:** WebKit then stops
   delivering `runtime.onMessage`. WebKit can also drop a namespace's JS wrapper (and anything added to
   it), so the script keeps references to what it patched.

2. **WebSockets freeze service workers (WebKit bug).** WebKit runs an extension's service worker on
   its web process's main thread, and `new WebSocket(...)` there waits on that same thread. The
   worker stops for good: no error, 0 % CPU. 1Password opens its sync socket right after sign-in, so
   sign-in spun forever. The compat script replaces `WebSocket` in workers with a stand-in that talks
   over the native-messaging port `browsa.websocket`; Browsa opens the real socket with
   `URLSessionWebSocketTask` (text and binary frames, close codes, `bufferedAmount`). Sockets carry the
   extension's origin, no cookies, at most 16 per extension and 1 MB per message.

3. **`navigator.locks` in workers.** WebKit's lock manager goes over IPC to a registry that can reject
   a service worker's requests and leave them pending. Locks only coordinate the extension's own code,
   so the compat script provides them inside the worker (exclusive/shared, FIFO per name,
   `ifAvailable`, `steal`, `signal`, `query`).

4. **Paused extension processes.** WebKit runs all of an extension's web content in one process and
   pauses it once none of its pages are in use. `inactiveSchedulingPolicy = .none` on the
   controller's web view configuration covers extension pages but not the service worker: 1Password's
   background froze for minutes after sign-in once the popup closed. Browsa keeps one hidden extension
   page (`_browsa_keepalive.html`) per extension, which is never paused and pings the background every
   20 s so it isn't unloaded as idle (which would drop its sync socket).

5. **Extension pages leaving for the web, and new windows.** An extension page that navigates to a
   website (1Password's Sign In) opens it in a normal tab, so the site gets Browsa's usual web view.
   `windows.create` opens its tabs in the current window, since Browsa has no extension popup windows.

Also: unpacked extensions get a stable `webkit-extension://` address derived from their id, so restored
tabs showing their pages still work. A Safari-app extension (1Password for Safari) is skipped when the
store version of the same extension is installed: the Safari copy expects to reach its desktop app,
which Browsa can't connect it to.

6. **Chrome constants and helpers on existing namespaces.** `offscreen.Reason`,
   `scripting.ExecutionWorld`, `runtime.getContexts`, `tabs.TAB_ID_NONE` and `windows.WINDOW_ID_*`, which
   extensions read at startup.

7. **Chrome user agent inside extensions.** These are Chrome builds, and some decide what they run in
   from `navigator.userAgent` (Bitwarden's device type is null without " Chrome/", and its background
   throws). Inside the extension only (background and its own pages), the user agent says Chrome;
   websites still see Browsa's. The compat script is also loaded into the extension's own HTML pages
   (popup, options), which use the same missing APIs.

8. **Request rules with alternatives.** WebKit turns `declarativeNetRequest` rules into its content blocker,
   whose patterns have no alternation, so a rule whose `regexFilter` has `a|b` is refused ("not a supported
   regular expression"). The compat script adds such a rule as one rule per alternative (up to eight). The
   first keeps the rule's id; the others get ids worked out from it (1,000,000,000 + id × 8 + n), so removing
   or replacing the rule takes them with it, and `getDynamicRules`/`getSessionRules` leave them out.
   Alternatives under a quantifier or a lookahead can't be split and are passed on as they are. It also adds
   Chrome's names for rule strings (`RuleActionType`, `ResourceType`, `RequestMethod`, `HeaderOperation`,
   `DomainType`) and `runtime.OnInstalledReason`. Mailtrack needs both: its two rules stop your own views of
   a sent message counting as the recipient opening it.

9. **Saving an encryption key freezes service workers (WebKit bug).** The same cause as the WebSocket one:
   storing a `CryptoKey` in IndexedDB from a worker waits for the main thread, which is the thread the worker is
   on. The background stops for good and, sharing its process, so do the extension's pages. A page doesn't wait,
   so the extensions in `ExtensionCompat.backgroundAsPage` (NordPass) get their background as a hidden page.
   WebKit protects such keys with a "WebCrypto Master Key" in the Mac's keychain. An ad hoc signed test build is
   a new app to macOS after every rebuild, so it asks for the login password again.

10. **`chrome.tts`, `navigator.connection`.** Reading aloud uses the Mac's voices (`ExtensionSpeech` in
   `ExtensionBridges.swift`); the connection always reads as a good one. DeepL and Photoshop use them.

11. **One extension at a time.** WebKit tells an extension that is loaded again that it was just installed, so
   adding, removing or updating one made all the others open their welcome pages and restart. Only the one that
   changed is reloaded now (`Library.reloadExtensions(only:)`).

12. **Tab sound (`chrome.tabCapture`).** WebKit has no tab capture. Browsa listens to WebKit's graphics process
   with macOS's audio tap and hands the extension a MediaStream (`ExtensionTabAudio.swift`). Every tab's sound
   comes out of that one process, so it's all of Browsa's sound rather than one tab's; other apps and the
   microphone aren't in it. Only for an extension that asks for `tabCapture`, only while its popup is open or
   within a minute of pressing its button, and not while a private window plays sound (unless the extension is
   allowed in private windows). macOS can ask for permission to record audio; if it's refused the extension
   hears silence. The picture can't be captured. Shazam uses it.

## Compatibility

### In the released app (1.3, November 2026)

Tried by hand by the maker in Browsa 1.3, signed in. This is the current state; the two passes below are the
history, and where they disagree with this table, this table is right.

| Extension | Result | Status |
|---|---|---|
| Grammarly | Signs in and checks writing in text fields. It didn't work before 1.3 (see the passes below). | ✅ Works |
| 1Password | Signs in, fills, and can unlock with the 1Password app | ✅ Works |

### Eight more (2026-12-23)

The SpikeBrowsa test app, on the Mac's own WebKit, with fixes 9 to 12. **Nobody was signed in**, so nothing that
needs an account was tried: for the password managers that is saving and filling.

| Extension | Version | Result | In the Library |
|---|---|---|---|
| DeepL | 1.111.0 | Popup and side panel work; translated English to German; reading aloud works through `chrome.tts` (tried on its own, not with its button) | Yes |
| Adobe Photoshop | 1.0.24 | The button opens its panel in the right sidebar; its badge is put on images. Adding and editing an image not tried | Yes |
| Grammarly | 14.1356.0 | Popup and side panel ask to sign in; attaches to pages | Yes |
| Canva | 1.1.2 | Popup asks to log in; attaches to pages | Yes |
| Dashlane | 6.2651.2 | Popup asks to log in; marks GitHub's log-in form | Yes |
| NordPass | 7.14.7 | Froze before fix 9. Now opens its welcome screens and puts its icon in GitHub's log-in field | Yes |
| Tag Assistant | 26.335.2.44 | Its background runs, and tagassistant.google.com can now reach it (`ExtensionExternal.googlePages`), but a debugging session didn't start in the test | No |
| Shazam | 2.7.0 | Named "Monkeys Spinning Monkeys" from a page playing it, and says when nothing is playing (fix 12). Needs no account | Yes |

### Mailtrack (2026-12-09)

Browsa Dev from main (7679770) with fix 8, same harness, nobody signed in. Mailtrack 12.106.4 installs, its
background starts without errors and stays up, and its popup shows "Sign in with Google". Before fix 8 its
background threw twice at startup (the missing constants, then the refused rule). Not tried yet, because it
needs a Gmail and a Mailtrack account: signing in, the ticks and compose button in Gmail, and whether an
email it tracks reports opens. Its per-account block rule also names `tabIds`, which WebKit doesn't have.

Then signed in (Josh, 2026-12-09 to 2026-12-21, Mailtrack 12.108.0 in Browsa Dev): it signs in with Google,
runs in Gmail and tracks sent email, and Mailtrack's dashboard shows it installed. Listed in
`verified-extensions.json` from 1.4.3. The `tabIds` part of its per-account rule is still ignored; it hasn't
shown up as a problem.

### First pass (2026-11-09)

Installed from the Chrome Web Store through Browsa's own add flow and checked with the debug harness
(`BROWSA_EXT_COMPAT_CHECK`, see `Mac/Sources/Support/ExtensionCompatCheck.swift`). Nobody was signed in.

| Extension | Version | Background | Popup | Core feature | Status |
|---|---|---|---|---|---|
| 1Password | 8.12.44.33 | ✅ | ✅ | Sign-in, sync, fill, passkeys (tested signed in) | ✅ Works |
| LastPass | 4.157.0 | ✅ | ✅ log-in screen | Its field icons appear on login pages | ✅ Ready for sign-in |
| Dashlane | 6.2645.0 | ✅ | ✅ log-in screen | Marks login forms (`data-dashlane-rid`) | ✅ Ready for sign-in |
| Grammarly | 14.1345.0 | ✅ | ✅ sign-up screen | Attaches to text areas (`grammarly-extension`) | ❌ then; ✅ works since 1.3 (table above) |
| uBlock Origin Lite | 2026.1103 | ✅ | ✅ | Blocks ad and tracker scripts (googlesyndication, google-analytics) | ✅ Works |
| Dark Reader | 4.9.135 | ✅ | ✅ | Pages go dark | ✅ Works |
| Paper Snapshot | 0.4.13 | ✅ | button, no popup | The button starts its element picker ("click to start") | ✅ Works; pasting into Paper not tried |
| Google Translate | 2.0.18 | ✅ | ✅ | Says page translation is "built into Chrome". The selected-text bubble didn't appear for a scripted selection (it may need a real mouse) | ⚠️ Partial (see 2026-11-11 below) |
| Bitwarden | 2026.10.2 | ✅ after the user-agent fix | ❌ stays on a spinner, no errors logged | Its in-page autofill script connects on every page | ❌ Popup doesn't finish loading |
| Proton Pass | 1.43.0 | ✅ | ❌ "having difficulties activating" | Not reached | ❌ Popup can't reach its background |

### Second pass (2026-11-11)

Browsa Dev from main (ad4002e), same harness, now with real AppKit key and mouse events for
extensions that ignore scripted ones (`isTrusted`).

| Extension | Version | Result | Status |
|---|---|---|---|
| uBlock Origin Lite | 2026.1103.1743 | Popup works; googlesyndication and google-analytics blocked | ✅ Verified |
| Dark Reader | 4.9.135 | Popup works; example.com goes dark | ✅ Verified |
| JSON Formatter | 0.10.2 | api.github.com shows formatted JSON with its Raw/Parsed toggle | ✅ Verified |
| Vimium | 2.4.2 | A real `f` key shows link hints; its popup works. A scripted key does nothing, as in Chrome. WebKit logs "content_scripts entry has no specified matches" for its second entry (`file:///` CSS only), which doesn't matter | ✅ Verified |
| Paper Snapshot | 0.4.13 | Snapshot and paste into Paper work (tested by hand), after adding offscreen documents and the clipboard fallback below | ✅ Verified |
| Grammarly | 14.1346.0 | Its sign-in server rejects the extension's `webkit-extension://` origin ("TOKEN_REFRESH_FAILED Invalid origin"), and the popup stays on "Grammarly is starting" (init times out). Needs Grammarly to accept Browsa; we don't fake Chrome's extension origin | ❌ Not supported |
| Bitwarden | 2026.10.2 | The popup now loads its welcome screen (Create account, Log in) instead of spinning. Its desktop-app connection fails every 10 s, as expected. Sign-in and fill not tried yet (needs an account) | ✅ Ready for sign-in |
| Proton Pass | 1.43.0 | Still "having difficulties activating". Its background logs "started" and then nothing, not even the 10 s heartbeat, so its worker seems stuck from the start; it restarts when the popup opens. Needs Web Inspector on the background | ❌ Not yet |
| Google Translate | 2.0.18 | Highlight and translate works by hand (the harness's synthetic double-click doesn't show the icon). Its bubble is a little hard to scroll; that's Google's own UI | ✅ Verified |

New in this pass:

- **Offscreen documents** (`ExtensionOffscreen.swift`). `chrome.offscreen.createDocument` makes a hidden
  extension page, one per extension, and answers once it has loaded; `hasDocument` and
  `runtime.getContexts` report it. Paper Snapshot and Google Translate use one.
- **Copying without a click.** WebKit refuses `document.execCommand('copy')` in an extension page that
  wasn't clicked. When it does, the compat script runs the page's own `copy` handler on a stand-in
  `DataTransfer` and Browsa writes the result to the pasteboard (`browsa.clipboard`), only for
  extensions with the `clipboardWrite` permission.
- **`storage.managed`** stand-in also answers Chrome's callback form. Grammarly's "Manage storage
  timeout" log lines still appear: its 3 s timer logs even when the answer came first.

Open leads for the one that doesn't work yet:

- **Bitwarden.** No error in the popup or background. It opens a `session` port to the background and
  then waits. Next: attach Safari's Web Inspector to the popup and background (they're inspectable in
  Debug builds) and see what it's waiting on.

### Third pass (2026-12-08): the extensions from issue #167

All four were downloaded from the Chrome Web Store and run in a WebKit harness with Browsa's
prepared copy (compat script in front of the background), then listed in `verified-extensions.json`.

| Extension | Store id | Version | Result in the harness |
|---|---|---|---|
| Proton Pass | `ghmbeldphafepmbegfdlkpapadhbakde` | 1.45.0 | Background boots and stays up; popup's `ENDPOINT_INIT` and `popup-…` port arrive; no errors |
| Proton VPN | `jplgfhpmjnbigmhklmmbgecoobifkmpa` | 1.3.14 | Background boots and stays up (10 s heartbeat); popup renders its onboarding |
| Save to Cosmos | `mgjneceglphcpbbfbhjplkpgfapebmdg` | 6.15.10 | Background boots clean and stays up |
| Lighthouse | `blipmdconlkpinefehnmjammfjpmpbjk` | 100.0.0.5 | No background; popup renders and reports via the PSI backend |

Three root causes, all fixed:

1. **Worker liveness (Proton Pass's "first press only" popup and missing autofill).** WebKit stops a
   service worker that gets no events, and once stopped its own timers never run again — the
   keep-alive page's first ping came 20 s after load, too late, so the worker logged "started" and
   was gone before its 10 s heartbeat. The popup then raced a cold background ("having difficulties
   activating"), and the in-page orchestrator had no background to ask for credentials. Fixes: the
   keep-alive page pings at once and every 5 s for its first minute (then Browsa's 20 s timer
   carries on), and the toolbar action pokes the keep-alive before the popup opens
   (`WebKitExtensions.pokeKeepAlive`).
2. **Classic workers in a subfolder (Save to Cosmos's "Load failed").** A classic worker's relative
   `importScripts` resolve against its own URL, so the generated entry now sits next to the original
   service worker (`js/_browsa_background.js`), not at the extension root (`ExtensionCompat.swift`).
3. **Missing namespaces and event fields.** Added to the compat script: `proxy` (bridged, below;
   when the bridge refuses, `settings.set` fails with `lastError` rather than being undefined,
   which Proton VPN would treat as success and show "connected" while traffic goes direct), `commands`, `system`,
   `tabCapture`, `desktopCapture`, and the MV2 `pageAction`/`browserAction` aliases (their
   `onClicked` shares `chrome.action.onClicked`, so a toolbar click on an extension with no popup
   still fires — Save to Cosmos's save button). webNavigation event details now get Chrome's
   `transitionType`/`transitionQualifiers` fields filled in (some extensions' `onCommitted` listeners threw
   on them). WebKit has `cookies`, `contextMenus` and `declarativeNetRequest` natively once the
   permissions are granted.

**Proton VPN's proxy is bridged for real** (`ExtensionProxy.swift`, `browsa.proxy`): WebKit has no
`chrome.proxy`, but it does have `WKWebsiteDataStore.proxyConfigurations`, so a `fixed_servers` set
becomes a Network.framework proxy configuration on every data store. WebKit never fires
`webRequest.onAuthRequired` (verified: the event exists but no proxy challenge reaches it, and the
navigation delegate isn't called for them either), so the compat script records the extension's own
`onAuthRequired` listeners and replays one with a synthetic proxy challenge when a proxy is set; the
credentials come back over the bridge and are attached with
`nw_proxy_config_set_username_and_password`. Proven end to end against a local auth-requiring proxy:
WebKit's CONNECT got a 407, retried with the extension's credentials, and went through. Notes: PAC
scripts have no Network.framework equivalent and are refused; tabs opened before the proxy was set
keep their old connections, so reload them; proxy credentials live in memory only.

Because a proxy sees every page you load, the bridge keeps Chrome's rules (`ExtensionProxy.swift`):

- Only an extension that has the `proxy` permission may use it: its own manifest needs it, or you allowed it later. Browsa's prepared
  copy gives every extension `nativeMessaging` for its own bridges, so that can't be the test.
- One extension controls the proxy: the one that set it. Another's `set` or `clear` is refused, and
  `proxy.settings.get` answers Chrome's `levelOfControl` so an extension can tell.
- The proxy goes when that extension is turned off or removed, or the extensions are reloaded.
- Private windows use it only when that extension is allowed in private windows (as Chrome does for
  incognito), and Browsa's own internal pages never do.

**2FA/TOTP autofill with Proton Pass works** — no extra WebKit support is needed, because Proton Pass
does it all in-page: its content script detects OTP fields (`autocomplete="one-time-code"` plus
heuristics), asks the worker `AUTOFILL_OTP_CHECK`, and if a vault item for the current site has a
TOTP secret the worker generates the code itself (`OTP_CODE_GENERATE`, in-worker crypto — the WASM
loads via the `WebAssembly.instantiate` fallback in WebKit) and the content script fills the field
or shows its inline OTP prompt. Verified in the harness up to the signed-in boundary: the content
script loads on a page with a `one-time-code` input and messages the (now keep-alive'd) worker. It
needs a signed-in vault, obviously, and an item for that site with a TOTP.

Extension context menus need no bridge either: WebKit puts `contextMenus.create` items into the page's
right-click menu itself, under a submenu named after the extension (verified in the harness — clicking
one fired `onClicked` in the worker with page URL, link/src URLs and tab id).

Known limits in WebKit, documented rather than faked: screen recording can't work (`tabCapture`/
`desktopCapture` don't exist, and `getDisplayMedia` needs a user gesture and can't capture system
audio on macOS), and passkeys through extensions need the MAIN-world content script. Signed-in
behaviour was reported by the contributor; check it signed in before a release.

The first launch after installing can be slow (Dashlane's and Dark Reader's popups were still loading
after 8 s on the first run, fine on the next).

### Bridges (overnight spike, 2026-11-11)

Three stand-ins now do the real thing, through native messages answered in-process
(`Packages/BrowserKit/Sources/WebKitEngine/ExtensionBridges.swift`):

- **`chrome.notifications.create/clear`** post macOS notifications (Browsa asks for permission once).
  `onClicked`/`onClosed` don't fire yet; clicking brings Browsa forward.
- **`chrome.sidePanel.open()`** shows the extension's page in the right panel, and
  **`setPanelBehavior({ openPanelOnActionClick: true })`** makes its toolbar button open the panel instead
  of firing `action.onClicked`, as in Chrome (remembered per extension). Many AI-sidebar and notes
  extensions rely on this. An extension with a side panel and no popup also opens its panel from the
  button. WebKit has a `chrome.sidePanel` of its own that Browsa can't show, so the compat script replaces it.
- **`chrome.downloads.download({ url, filename })`** downloads through the tab in front with WebKit's own
  download machinery (cookies, progress, the Downloads panel). `blob:` URLs are read by the compat script
  and sent as `data:` (up to 50 MB). `filename` is honoured (its last part; no subfolders).
- **The `tabs` permission shows titles and addresses, and opens nothing.** WebKit has no such middle ground: it hides
  both on sites the extension can't open, and asks Browsa for those sites whenever the extension lists its tabs. Up to
  1.4, "Every Site It Asks For" said yes, so an extension with only `tabs` and `scripting` could read any page. Browsa
  now never says yes to that question; the sites an extension may open are the ones granted when it loads. A list of
  tabs shows titles and addresses only while WebKit writes it (`listing` and `shouldBypassPermissions` in
  `WebKitExtensions.swift`), and `extension-compat.js` fills in `tabs.get`, searches by address or title, `onUpdated`
  and `onCreated` from that list. Scripts, styles, screenshots and cookies stay refused. This also means a tab manager
  works in "When You Click It" mode.
- **`chrome.permissions`** (`contains`, `request`, `remove`, `getAll`) is answered by Browsa
  (`ExtensionPermissions.swift`, `browsa.permissions`), not WebKit. WebKit throws on permissions it doesn't
  know (`downloads`, `proxy`), which stopped FireShot saving, and it always counts `nativeMessaging` as granted
  because Browsa's prepared copy adds it.

## Permissions an extension may ask for later

`optional_permissions` and `optional_host_permissions` are listed on the add sheet but not given. When the
extension calls `chrome.permissions.request`, Browsa asks you, in the same words as the add sheet:

- Only what the manifest names can be asked for, and only from a click (in the extension's page, or its toolbar
  button within the last minute). After a No it can't ask again for 30 seconds.
- A Yes is kept per extension (`ExtensionGrants`) until you turn it off on the extension's page in the Library,
  the extension gives it back, or you remove the extension.
- Browsa's own bridges (`proxy`, `tabCapture`, native messaging, `downloads`, `notifications`, `tts`) check that
  the extension has the permission now, not only that its manifest mentions it.
- Up to 1.4 Browsa gave optional permissions without asking. Those aren't carried over, since you never agreed to
  them: an extension that used one asks the next time it needs it.
- The question is a sheet in the add sheet's design (`AllowMoreSheet`, `AddSheet.swift`). Return and Escape both say no.
- An update that adds an optional permission installs by itself. One that needs a new permission from the start,
  including one that was optional before, waits for you and lists what's new.

## Not supported

- **Desktop-app connections** (1Password's or Bitwarden's app unlock, native messaging in general).
  Those helpers only trust a signed list of known browsers. Extensions fall back to working on their
  own (1Password: sign in inside the extension).
- APIs listed above as stand-ins don't do anything yet (notifications, downloads, side panels,
  `identity.launchWebAuthFlow`). Each can become a real Browsa feature when an extension needs it.

## Debugging

In Debug builds, `BROWSA_EXT_DIAGNOSTICS=1` adds a second script to every background that logs to
Browsa's stdout (`[ext-log]`): start, a 10 s heartbeat (and `PAUSED for Ns` if the process was
paused), errors, WebSocket opens and closes, and the *names* of incoming messages and their senders,
never their contents. Launch with `NSUnbufferedIO=YES` and redirect stdout to a file.

The diagnosis of fixes 2 and 4 follows the write-up of Lily, another WebKit browser
(github.com/pwngoblin/Lily, docs/EXTENSIONS.md). Browsa's code is its own.
