# What Browsa for Mac does, and where to check it

For anyone comparing browsers, people and agents alike. Each row says whether the released Mac app has the
feature, the version it arrived in, and where the evidence is: the source, a test, and the What's New entry (each
has a short clip on [browsa.app/whats-new](https://browsa.app/whats-new/)). The rows that say **No** are as
deliberate as the ones that say Yes.

Current release: **1.5** (30 December 2026). Release notes: [`docs/release-notes/mac`](release-notes/mac/). Paths are
from the repository root.

## Organising tabs

| Feature | In 1.5 | Since | Evidence |
|---|---|---|---|
| Vertical sidebar, hideable | Yes | 1.0 | `Mac/Sources/Views/Sidebar.swift`, `Mac/Sources/Views/BrowserWindow.swift` |
| **Tabs across the top** (a tab bar above the page; with folders as chips that open in place) | Yes | **1.5** | `Mac/Sources/Views/TopTabBar.swift`, `TabLayout` in `Packages/BrowserKit/Sources/BrowserCore/TabLayout.swift` (tests `TabLayoutTests.swift`); Settings › Tabs & Windows › "Show tabs in", the Tabs menu, ⌘K "Tabs in Top Bar" |
| **Compact sidebar as a narrow icon rail** (favicons stacked vertically, folders included; title and address in the tooltip and hover preview; the full sidebar is one click away, or peeks over the page when undocked) | Yes | **1.5** | `TabDensity.compactRailWidth` in `TabLayout.swift`, `CompactSidebarRail` in `Mac/Sources/Views/Sidebar.swift`, `TabRow` in `Mac/Sources/Views/SpaceTabs.swift`; Settings › Tabs & Windows › "Sidebar rows" |
| **Hover preview of a tab** (rest the pointer on a sidebar row or top-bar chip) | Yes | **1.5** | `Mac/Sources/Views/TabPreview.swift` — a snapshot of the page only when the tab is already loaded, so hovering never wakes one; off by default, the switch is in Settings › Tabs & Windows |
| **Drag tab chips in the top bar to regroup them live** (the sidebar has dragged tabs, into folders too, since 1.3) | Yes | **1.5** | `TopTabBar.swift` (`dropDestination` → `Browser.move(_:before:pinned:)`); sidebar drag in `Mac/Sources/Views/SidebarDragging.swift` |
| Clear Today's Tabs off the New Tab row, on menus instead (Tabs menu, ⌘K, right-click on the sidebar's New Tab row or empty space) | Yes | **1.5** | `Mac/Sources/Views/SpaceTabs.swift` (`NewTabRow` context menu, the list's context menu); the hover button next to New Tab is gone |
| Spaces, each with its own pinned and Today tabs | Yes | 1.0 | `Packages/BrowserKit/Sources/BrowserCore/Models.swift`, `Mac/Sources/Views/SpaceTabs.swift` |
| Swipe between Spaces | Yes | 1.0 | `Mac/Sources/Support/SpaceSwipe.swift` |
| **A profile for each Space** (separate cookies and logins; several Spaces can share one) | **Yes** | **1.3** | `Mac/Sources/State/Library.swift` (`// MARK: Profiles`, `profile(for:)`), Settings › Spaces; `website/whats-new/2026-11-25-space-profiles.md`. History, site permissions and extensions are shared by every profile. |
| Favourites shared by every Space (20 at most, since 1.4) | Yes | 1.0 | `Mac/Sources/Views/Sidebar.swift`, `Packages/BrowserKit/Sources/BrowserCore/FavoriteRules.swift` |
| **Pinned tabs in folders, and folders in folders** | **Yes** | **1.3** | `Packages/BrowserKit/Sources/BrowserCore/PinnedFolders.swift`, `Mac/Sources/State/Library+PinnedFolders.swift`; tests `PinnedFoldersTests.swift`; `website/whats-new/2026-11-25-pinned-folders.md` |
| **Live Folders** (GitHub pull requests and review requests; GitLab merge requests; a site's feed) | **Yes** | **1.3** | `Packages/BrowserKit/Sources/BrowserCore/LiveFolders.swift`, `Packages/BrowserKit/Sources/BrowserCore/GitLab.swift`, `Mac/Sources/State/Library+LiveFolders.swift`; tests `LiveFoldersTests.swift`; `website/whats-new/2026-11-25-live-folders.md`. Off until turned on in the Library. |
| Folders among Today's tabs, not only pinned ones; a colour and icon for any folder | Yes | **1.5** | `Packages/BrowserKit/Sources/BrowserCore/TodayFolders.swift` (tests `TodayFoldersTests.swift`), `Mac/Sources/Views/FolderLook.swift`. Folders in Today stay on this Mac: the sync server only keeps pinned ones |
| A favourite in one Space only | Yes | **1.5** | `Favorite.spaceID`, `FavoriteRules.shown`; right-click a favourite |
| Tabs archive themselves and can be brought back | Yes | 1.0 | `Mac/Sources/State/Library.swift` |
| **Automatic tab unloading** (a tab you haven't looked at for a while gives up its page's memory, and reloads as it was when you go back to it) | Yes | **1.5** | `UnloadRules` in `Packages/BrowserKit/Sources/BrowserCore/TabLifecycle.swift` (tests `UnloadRulesTests.swift`), `Library.unloadIdleTabs` in `Mac/Sources/State/Library.swift`; Settings › Tabs & Windows › "Unload inactive tabs after" — an hour to start, Never turns it off, and pinned tabs, favourites, sites allowed to send notifications, busy ones (a call, playing audio, a half-written message) and a video floated out always stay |
| A colour and shade for each Space | Yes | 1.2 | `Mac/Sources/Views/SpaceTheme.swift` |

## Browsing

| Feature | In 1.5 | Since | Evidence |
|---|---|---|---|
| **Split View** (two or three tabs side by side, one row in the sidebar; works in the top-bar layout too, since the panes live in the page area) | **Yes** | **1.3** | `Mac/Sources/State/SplitView.swift`, `Mac/Sources/Views/SplitPages.swift`; `website/whats-new/2026-11-25-split-view.md` |
| A name, colour and icon for a split; its sidebar row takes the colour, at a strength from 1 to 10 | Yes | **1.5** | `Mac/Sources/Views/SplitStyle.swift`, kept with the split in `Mac/Sources/State/SplitView.swift` (this Mac only). Right-click a split's tab › Name and Colour…, or Style in a pane's controls. Not for private tabs |
| Link preview (Peek, ⌥-click; ⇧-click too since 1.5) | Yes | 1.1 | `Mac/Sources/Views/Glance.swift`, [`docs/glance.md`](glance.md) |
| Empty Space screen: Browsa's orb in the Space's colours, swelling toward the pointer (rests after 24 seconds, with Reduce Motion, or when another app is in front) | Yes | **1.5** | `Mac/Sources/Views/EmptyPage.swift`, `EmptyOrb.metal`, `OrbColors.swift` |
| Little window: a small window with one page and no sidebar, for links from other apps or a quick look-up (Arc's Little Arc) | **Yes**, off until turned on | **1.4.1** | `Mac/Sources/State/LittleWindow.swift`, rules in `Packages/BrowserKit/Sources/BrowserCore/LittleWindowRules.swift`. Settings › General › Links › "Use a little window for them" sends links from other apps there, unless a Space Routing rule claims the link ([`docs/space-routing.md`](space-routing.md)). File › New Little Window (or ⌘K) opens an empty one to type in; its key is ⌥⌘N since 1.5. In the window: ⌘O (or ⌘Return) keeps the page as a tab in the Space links go to, ⌘W closes and forgets it, ⌘L edits the address, ⌘R reloads, ⌘[ and ⌘] go back and forward. It uses that Space's sign-ins. What you look at there isn't added to history, synced or reopened at launch. A site asking for the camera, microphone or location for the first time is refused there: open it as a tab to be asked. |
| Windows that share tabs, and moving a tab to another open window | **Yes**, sharing off until turned on | **1.4.2** | Settings › Tabs › "Share tabs across windows" (`Library.windowsShareTabs`). Off, each window keeps its own Today tabs, and a Today tab's right-click Move to › lists the other open windows (`Browser.move(_:toWindow:)`). On, every window lists all Today tabs and closing a window archives nothing. A page can only be in one window: a tab picked in two shows in the one that picked it last (`Library.window(showing:)`), and the other shows a note with Show Here and Go to Window (`ShownElsewherePage` in `Mac/Sources/Views/PageArea.swift`). |
| Pinned tabs shared across Spaces | **Yes**, off until turned on | **1.4.3** | Settings › Spaces › "Share pinned tabs across Spaces" (`Preferences.sharesPinnedTabs`, device-only). Every Space gets the same pins and folders, each a copy of its own signed in with that Space's profile; Live Folders stay per Space. Rules: `Packages/BrowserKit/Sources/BrowserCore/SharedPins.swift` (`SharedPins.reconcile`, tests in `SharedPinsTests`); applied by `Mac/Sources/State/Library+SharedPins.swift`. |
| Pick several tabs with ⌘ or ⇧ and act on them together | Yes | **1.5** | `Mac/Sources/State/TabPicking.swift`. |
| Tidy Tabs: loose tabs sorted into folders by site, with Undo | Yes | **1.5** | `Mac/Sources/State/TidyTabs.swift`; the sidebar's right-click menu and ⌘K. |
| App icons: eighteen patterns beside the standard icon, each in any colour, and Customise to play a pattern and stop it anywhere, change how it lies, or find a new one. It holds in the Dock while Browsa is closed | Yes | **1.5** | `AppIconWindow.swift`, `AppIconControls.swift`, `AppIconPicture.swift` and `AppIconPlate.swift` in `Mac/Sources/Views`, `Mac/Sources/Support/AppIcon.swift`, `AppIconDesign.swift` and `OrbShape.swift` in BrowserCore (tests `AppIconDesignTests.swift`), and a Dock plug-in in `Mac/DockTile`; Settings › Appearance › App Icon. With macOS's Clear and Tinted icons the standard one shows: only macOS can draw those |
| Smart Folders plugin: new folders named and given an icon, and Tidy Tabs by topic, by Apple's model on this Mac | **Yes**, off until turned on | **1.5** | `Mac/Sources/Library/SmartFolders.swift`; Library › Smart Folders. Nothing asks the model for anything while it's off. |
| Scratchpad plugin: a page of plain text as a tab, or beside the page you're on | **Yes**, off until turned on | **1.5** | `Mac/Sources/Views/NotePage.swift`; Library › Scratchpad. Kept on this Mac, in `Pages` in Browsa's support folder. |
| Reopen a closed window with its tabs, folders and splits | Yes | **1.5** | `Library.reopenClosedWindow`. Windows closed since launch. |
| Tab previews with play and pause | Yes | **1.5** | `Mac/Sources/Views/TabPreview.swift`. |
| Mute a site; clear one site's cookies and data; save a page as PDF; play a video over AirPlay | Yes | **1.5** | Site menu, tab menu and command bar. Chromecast isn't supported. |
| Handoff to and from iPhone, iPad and other Macs | Yes | **1.5** | Both apps. The receiving device needs Browsa as its default browser. Not yet tried between two devices. |
| AppleScript, and Raycast script commands | Yes | **1.5** | `Mac/Resources/Browsa.sdef`, `Mac/Sources/State/Scripting.swift`, [`tools/raycast`](../tools/raycast/README.md). Private tabs are never listed. |
| Address bar in the page, in the page's own colour (Integrated) | Yes | **1.5** | `Mac/Sources/Views/PageSurface.swift`, Settings › Appearance › Address bar |
| Grain in a Space's theme | Yes | **1.5** | `themeGrain` in `Packages/BrowserKit/Sources/BrowserCore/Models.swift`, `SurfaceGrain` in `Mac/Sources/Support/Style.swift`; synced |
| Arc, Dia, Zen and Firefox shortcut presets | Yes | **1.5** | `Mac/Sources/State/Shortcuts.swift` |
| Turn features on and off during onboarding, AI included and never needed; an add-on asks one question at most | Yes | **1.5** | `Mac/Sources/Welcome/WelcomeLibrary.swift`, `WelcomeQuestions.swift` |
| Pick a layout during onboarding: tabs, address bar and sidebar, tried in a picture and then applied | Yes | **1.5** | `Mac/Sources/Welcome/WelcomeLook.swift` |
| Easels: pages, notes, to-do lists, columns, pictures, PDFs, shapes with words, lines and drawings (pen, marker, eraser) on a canvas, in groups and sections, with templates | No | #169 | `Mac/Sources/Easels/`. "Sort into Columns" uses the model on this Mac. Kept on this Mac, and if you pick a folder (iCloud Drive, Dropbox or any other), kept the same there as well: `EaselCloud.swift`, merged thing by thing with `ThreeWay.swift`. That folder is as private as the drive it is in; Browsa does not encrypt it. The Easels side panel lists all of them and moves one to the Trash, with Undo; in a folder, a `.deleted` file tells your other Macs. Smart guides and snapping (`SmartGuides.swift`; ⌘ lets go, ⇧ keeps to one line), and lines that go to the side of a card you choose (`ElbowRoute.swift`). Also tables, comments you can answer and resolve, lines with labels between things or on their own, reaction stickers, and any file as a copy (a PDF turns its pages) or as a link to where it is. With AI on, a menu sums up or sorts notes, makes diagrams and mind maps, reads Mermaid code, and cuts out, enlarges or edits pictures, all on this Mac. Export to Miro, FigJam, Milanote, Whimsical and Freeform saves or copies the best each can take (PDF, picture, CSV or Mermaid). |
| Work on an easel together, live, on the same network | No | #169 | `Mac/Sources/Easels/EaselLive.swift`; `LiveBoard.swift` and `LiveRoom.swift` in `Packages/BrowserKit/Sources/BrowserCore/`, tests `LiveBoardTests.swift`. Mac to Mac, encrypted with a key in the invitation, no server; over the internet would need one |
| Command bar (⌘T, ⌘K) with sums and !bangs | Yes | 1.0, bangs 1.1 | `Mac/Sources/Views/CommandBar.swift`, `Packages/BrowserKit/Sources/Suggest/Bangs.swift`; tests `BangsAndCalculatorTests.swift` |
| Rules that send links to a Space (Space Routing) | Yes | 1.1 | `Mac/Sources/State/SpaceRouting.swift`, [`docs/space-routing.md`](space-routing.md) |
| Space Routing for links from other apps: to the current Space or a little window too; Arc's routes come along on import | Yes | **1.5** | `Packages/BrowserKit/Sources/BrowserCore/SpaceRoutes.swift`, [`docs/space-routing.md`](space-routing.md); tests `SpaceRoutesTests.swift` |
| Open email links in an app or on a website | Yes | **1.5** | `Mac/Sources/State/EmailLinks.swift`, Settings › General › Links |
| **Boosts** (a site's font, colour and look; zap parts of a page; your own CSS and scripts) | **Yes** | **1.2.1, make your own 1.3** | `Packages/BrowserKit/Sources/BrowserEngine/Boosts.swift`, `Mac/Sources/State/UserBoosts.swift`, `Mac/Sources/Views/BoostPanel.swift`, [`docs/boosts.md`](boosts.md); `website/whats-new/2026-11-25-your-own-boosts.md` |
| **Picture in picture when you leave a playing video** | **Yes** | **1.3** | `Mac/Sources/VideoPiP.swift`; `website/whats-new/2026-11-25-picture-in-picture.md`. Calls float in their own window (`Mac/Sources/CallPiP.swift`). |
| **Controls in the sidebar for media playing in a tab you left** (a mini player) | **Yes** | **1.3** | Part of Picture in Picture, same What's New entry: playing tabs get a play and pause button in the sidebar, and a tab playing out of sight shows as a card there (`NowPlaying` in `Mac/Sources/Views/MediaControls.swift`, placed in `Mac/Sources/Views/Sidebar.swift`) |
| Swipe back and forward | Yes | 1.0 | `Packages/BrowserKit/Sources/WebKitEngine/WebKitPage.swift` |
| **⌃Tab in recently used order** (hold Control and press Tab again to go further back) | **Yes** | **1.3.1** | `Mac/Sources/State/Browser.swift` (`// MARK: ⌃Tab`, `cycleRecentTab`); on by default, Settings › Tabs & Windows turns it back to sidebar order; `website/whats-new/2026-11-26-improvements-1-3-1.md` |
| Copy a clean link (⇧⌘C) | Yes | 1.0 | `Packages/BrowserKit/Sources/BrowserCore/LinkCleaner.swift`; tests `LinkCleanerTests.swift` |
| **Screenshot of the page as it's showing** (saved to Downloads and listed there) | **Yes** | **1.3.1** | `Mac/Sources/State/Library+Downloads.swift` (`saveScreenshot`); `website/whats-new/2026-11-26-screenshots.md`. View › Take Screenshot in 1.4; once the capture editor (next rows) is released it becomes View › Capture › Capture Visible Page and opens there first |
| Capture a chosen area of the page (⇧⌘2), or the full length of a page | **Yes** | **1.4.1** | View › Capture, ⌘K "Capture…". `Mac/Sources/Capture/Browser+Capture.swift` (the area overlay too), `Packages/BrowserKit/Sources/WebKitEngine/WebKitPage+FullPage.swift` (scrolls and joins screenfuls; stops at 20,000 pixels tall), `Packages/BrowserKit/Sources/BrowserCore/CaptureGeometry.swift`; tests `CaptureTests.swift`. A page that scrolls inside a panel of its own, not the window, is captured only as far as it shows |
| Mark up a capture (ellipse, arrow, rectangle, line, pen, text; red by default), then copy it or save it as a PNG or PDF | **Yes** | **1.4.1** | Every capture opens in its own editor window: `Mac/Sources/Capture/CaptureEditor.swift`, `AnnotationCanvas.swift`, `AnnotationRenderer.swift`; the marks and the rule for what closing does (it saves to Downloads unless copied, saved or discarded) are in `Packages/BrowserKit/Sources/BrowserCore/Annotations.swift`; tests `CaptureTests.swift` |
| Screenshot of a chosen element | Yes | **1.5** | `Mac/Sources/Capture/Browser+Capture.swift` (`captureElement`). ⌥⇧⌘E or the puzzle piece; scroll or ↑↓ for a bigger or smaller block |
| **Drag a finished download out of the downloads list** (onto a page or into another app) | **Yes** | **1.3.1** | `Mac/Sources/Views/SpaceTabs.swift` (`DownloadsPanel`); Downloads also opens beside the page when a file finishes (`Mac/Sources/State/Library+Downloads.swift`) |
| Performance Monitor (CPU and memory by tab; unload a stuck one) | Yes | 1.3 | `Mac/Sources/Performance/`; `website/whats-new/2026-11-25-performance.md` |

## Compatibility and moving in

| Feature | In 1.5 | Since | Evidence |
|---|---|---|---|
| Import from Arc (Spaces, pinned and open tabs, favourites) | Yes | 1.0 | `Mac/Sources/Import/BrowserImport.swift` |
| Chrome Web Store extensions | Yes | 1.0 | `Packages/BrowserKit/Sources/WebKitEngine/WebKitExtensions.swift`, `ExtensionCompat.swift`; tested extensions and results, failures included: [`docs/web-extensions.md`](web-extensions.md). 1Password, Proton Pass, Proton VPN, Save to Cosmos, Lighthouse, Mailtrack, Grammarly, uBlock Origin Lite and Dark Reader work. |
| **DRM streaming** (FairPlay) | **Yes** | 1.0 | [`docs/drm.md`](drm.md): FairPlay is offered by Browsa's own bundled WebKit (a check anyone can run, `tools/drm-check`), and Netflix, Disney+, Apple TV+ and BritBox were played in 1.3 |
| Passkeys | Partly | | WebKit's own passkeys need Apple's browser entitlement, which the build doesn't have (`Packages/BrowserKit/Sources/WebKitEngine/WebKitEngine.swift`). Passkeys through 1Password's extension work ([`docs/web-extensions.md`](web-extensions.md)). |
| **Sync between Macs** (Spaces, tabs, favourites and history; optional, email-code sign-in, not end-to-end encrypted; iPhone and iPad to follow) | **Yes** | **1.4** | `Packages/BrowserKit/Sources/Sync`, `Packages/BrowserKit/Sources/SyncWiring`, `Mac/Sources/Views/SyncSettings.swift`, server in `sync/`; `docs/sync.md`; Settings › Sync; what it stores: [privacy](https://browsa.app/privacy/#sync); `website/whats-new/2026-12-03-sync.md` |
| iPhone and iPad app | Not released | | In this repository (`App/`), no public build yet |
| **Export Spaces to a file** (Favourites and every Space, as a bookmarks file any browser imports) | **Yes** | **1.3.1** | `Packages/BrowserKit/Sources/BrowserCore/BookmarksExport.swift`, `Mac/Sources/State/Library+Export.swift`; tests `BookmarksExportTests.swift`; Settings › Spaces; `website/whats-new/2026-11-26-export-spaces.md`. Private tabs are left out. Boosts and Space Routing rules export too |

## Extras

| Feature | In 1.5 | Since | Evidence |
|---|---|---|---|
| Ad, tracker and cookie-banner blocking built in | Yes | 1.0 | `Packages/BrowserKit/Sources/BrowserCore/ContentBlocker.swift`, `CookieBanners.swift` |
| Puzzle piece with extensions, Capture, Boost and Zap as tiles | Yes | **1.5** | `Mac/Sources/Views/PagePanel.swift` |
| Cross-site cookies blocked and trackers learned on the Mac | Yes, WebKit's own | 1.0 | WebKit's tracking prevention, on by default; `PrivacySwitches.preventCrossSiteTracking` now makes sure of it (#169) |
| A lock beside the site's icon when a page's connection isn't secure; the site menu always says how it's connected and shows the certificate | Yes | **1.5** | `Mac/Sources/Views/ConnectionSecurity.swift`. |
| Ask before opening a site that has no encryption | Yes | **1.5** | `Mac/Sources/State/UnencryptedSites.swift`, Settings › Privacy. The answer lasts until Browsa quits, or the private Space closes. Sites on your own network aren't asked about. |
| Encrypted site lookups with Cloudflare, Quad9 or AdGuard, off by default | Yes | **1.5** | `LookupRelay.swift`, Settings › Privacy. If the service can't be reached pages fail; they never fall back to ordinary lookups. A network's own filtering (a Pi-hole, a work network) no longer applies. |
| Private windows always block known trackers and clean links | Yes | **1.5** | `Library.protectsPrivateWindows`, Settings › Privacy |
| New extensions see a site only when you click them there | Yes | **1.5** | `ExtensionAccess` in `WebKitExtensions.swift`. The password managers and blockers Browsa has tested start with every site. Extensions added before keep every site; change it on the extension's page in the Library |
| Extensions ask before using a permission they only said they might need | Yes | **1.5** | `ExtensionPermissions.swift`; the add sheet lists them, the extension's page has a switch for each. See [`docs/web-extensions.md`](web-extensions.md) |
| Hides your IP address from trackers | Partly | | No relay like Apple's. A blocked tracker is never contacted, so it sees nothing; the sites you visit see your address |
| Change any keyboard shortcut; Arc, Chrome and Safari presets | Yes | 1.0 | `Mac/Sources/State/Shortcuts.swift` |
| Call audio engine and a floating call window | Yes | 1.1 | `Spike/CallAudio/`, `Mac/Sources/CallPiP.swift` |
| Tools for coding agents (Notes, Radar, a localhost MCP server; the agent has its own cursor, and you can take over) | Yes, off until turned on | 1.0 | `Mac/Sources/Agents/`, `Mac/Sources/Workbench/`, [`docs/extensibility.md`](extensibility.md) |
| Built-in AI | No | | Browsa sends nothing to an AI service. The Smart Folders plugin, off until turned on, uses Apple's model on this Mac |

## Extension formats

| Format | In 1.5 | Evidence |
|---|---|---|
| Manifest V3 | Yes | [`docs/web-extensions.md`](web-extensions.md) |
| Manifest V2 | Not tested | The manifest reader accepts it (`Packages/BrowserKit/Sources/Extensibility/ExtensionManifest.swift`); no MV2 extension has been tried |
| Firefox add-ons | Partly | They install from addons.mozilla.org on the same runtime (`Packages/BrowserKit/Sources/Extensibility/ExtensionSources.swift`); none has been tested |
| Safari extensions | Partly | Behind an experimental setting, off by default |
