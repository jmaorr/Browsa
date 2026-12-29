# The Library

`browsa://library` is where people add things to Browsa. It lists, in order:

1. **Packs**: sets of plugins switched on together. Today, the Agent Pack (Radar, Notes, Agents) and, once the Developer plugin is in, the Developer Pack (Radar, Developer, Performance Monitor). Turning a pack off leaves on what another pack that's on still uses.
2. **Plugins**: tools built into Browsa, most by us and some by others, each saying who made it. Off by default for new installs; onboarding (or the Agent Pack) turns them on.
3. **Privacy**: the ad and tracker blocker, cookie banner decliner and link cleaning. On by default. They're settings under the hood (`BrowserSettings.blockContent`, `declineCookieBanners`, `cleanLinks`); the Library shows each as a plugin with its own switch, so their value is visible.
4. **Extensions**: verified extensions to add in one click, then everything you've added.

Every plugin, pack and added extension has its own page. Links open them directly: `browsa://library`, `browsa://library/agent-pack`, `browsa://library/notes`, or `browsa://library/<Chrome Web Store id>` for an added extension. In code, `browser.openLibrary("agent-pack")`. A search with no matches offers the same words in the Chrome Web Store.

The Library is the only place to manage extensions: Settings has no Extensions tab, and Manage Extensions in the address bar, the sidebar's config menu and ⌘K all open it.

Code: `Mac/Sources/Library/LibraryPage.swift`. On/off goes through `LibraryActions.set(_:on:in:)`; onboarding should call `LibraryActions.setAgentPack(true, in:)`.

### Adding a plugin

Our own plugins and packs switch on straight away. The first time a plugin made by someone else is turned on, from its card, its page or ⌘K, a sheet says who made it and what it will do, and asks (`AddPluginSheet`, `AddSheet.swift`); a pack with one in it does the same (`AddPackSheet`). After that its switch works straight away. Onboarding and announcement buttons don't ask, since they say what they turn on. Switches go through `LibraryActions.flip` and `flipPack`; `set` changes a plugin without asking.

Each plugin says who made it: `PluginInfo.author`, "Browsa" unless set. A plugin by someone else is still part of the app, reviewed like the rest. `PluginInfo.abilities` are listed on every plugin's page under "What it can do", ours included, and on the sheet: keep them true when the plugin changes.

## Verified extensions

`Mac/Resources/Library/verified-extensions.json` is the list shown under "Verified to work in Browsa". Each entry is a Chrome Web Store ID plus display details:

```json
{ "id": "aeblfdkhhhdcdjpifhhbdiojplfjncoa", "name": "1Password", "blurb": "…",
  "category": "Passwords", "tint": "#1a8cff", "tested": "2026-11-08" }
```

### Promoting an extension

1. Install it in Browsa from its Chrome Web Store link.
2. Run through the checks in the extension test list (project file `browsa-mac/extension-test-list.md`): background, popup, what it does on pages, sign-in if it has one.
3. If it all works, add an entry to `verified-extensions.json` with today's date in `tested`, and mark it ✅ in the test list.
4. Open a PR. It ships with the next build.

Later, the same file can be served from browsa.app so the list grows without an app update. Keep the format stable for that.

### What we say about the rest

The Add Chrome Extension sheet says plainly that only verified extensions are tested, and names what usually doesn't work: desktop-app unlock, DevTools panels, and anything using `chrome.debugger`.

## Extension addresses and apps on the Mac

Chrome Web Store extensions run as they do in Chrome: their pages live at `chrome-extension://<id>/` and `chrome.runtime.id` is the bare 32-letter id. Extensions installed before this change keep their old `webkit-extension://` address and `chrome:<id>` id, so nothing they saved is lost; removing one and adding it again moves it over. `defaults write com.orriginal.browsa extensions.chromeAddressForAll -bool true` moves every one, for testing. Code: `ExtensionAddress.swift`.

Extensions that talk to an app on the Mac (1Password's desktop app, Bitwarden's Touch ID unlock) use Chrome's native messaging: Browsa reads the host files apps register in Chrome's, Edge's, Brave's, Arc's and other Chromium browsers' `NativeMessagingHosts` folders, and starts the host only for a store extension whose own manifest asks for `nativeMessaging` and whose origin the host lists. Some apps also check which browser is calling: for 1Password, add Browsa in 1Password › Settings › Browser › Add Browser. Code: `ExtensionNativeHosts.swift`, adapted from Search (Office Commun, MIT; notice in the file).

## Safari extensions

Browsa can load Safari extensions bundled in apps on the Mac (`WKWebExtension(appExtensionBundle:)`). It's off for everyone (reset once, for people who had it on) and isn't in the Library: the switch is in Settings › Engine, marked experimental. When it's on, they're listed under Added, and a verified card offers the Chrome version; once that's added, the engine skips the Safari copy. Extensions that talk to their own app through native messaging don't work: WebKit reports "Native messaging is not supported", and 1Password's helper rejects the `webkit-extension://` origin. So password managers need their Chrome extension instead. Extensions that work on their own may be fine but are untested.

## Third-party plugins (not shown yet)

`PluginInfo` is the shape a third-party plugin's manifest will map to (a `browsa` block in an extension manifest: id, title, symbol, tint, surfaces). Nothing in the app lists or loads third-party plugins yet. When we open it up, the docs for building and submitting one can be published first, and the Library gets a section once there's something to show.
