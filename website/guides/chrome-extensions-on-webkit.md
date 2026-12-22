---
title: Chrome extensions that work in a WebKit browser
description: Browsa runs Chrome extensions on WebKit, the engine behind Safari. The extensions we've tested, the ones that are only partly checked, and what won't work.
answer: You can use Chrome extensions without using Chrome. Browsa installs them straight from the Chrome Web Store and runs them on WebKit, the engine behind Safari. We've tested 13 that work, and most others run too.
date: 2026-12-22
order: 3
video: /media/whats-new/library.mp4
poster: /media/whats-new/library.webp
alt: The Library in Browsa, with cards for its own tools and for extensions, being turned on one at a time.
---
## Extensions we've tested

| Extension | What it's for |
|---|---|
| 1Password | Passwords and passkeys |
| Proton Pass | Passwords |
| Proton VPN | VPN for your browsing |
| uBlock Origin Lite | Ad and tracker blocking |
| Dark Reader | Dark mode for any site |
| Grammarly | Writing help |
| Google Translate | Translating selected text |
| Vimium | Browsing from the keyboard |
| JSON Formatter | Reading JSON |
| Lighthouse | Checking a page's performance |
| Paper Snapshot | Copying pages into Paper |
| Save to Cosmos | Saving to Cosmos |
| Mailtrack | Email tracking in Gmail |

We've run each of these in Browsa. That's a check that they work, not a review of their privacy.

**Only partly checked:** LastPass, Dashlane and Bitwarden install and reach their log-in screens, but we haven't tested them signed in.

## How to add one

1. Open the Library from the menu at the bottom of the sidebar, or press ⌘K and then Tab.
2. Choose a tested extension and add it with one click, or paste a link from the Chrome Web Store.
3. Check what it's asking to do, then add it.

Browsa checks for updates once a day. If an update wants more permissions, it waits until you say yes.

## What won't work

- **Developer tools panels**, and extensions that use `chrome.debugger`
- **Blocking with `webRequest`.** Extensions that use the newer `declarativeNetRequest` rules work
- **Some links to desktop apps.** An extension that talks to an app on your Mac needs that app to accept Browsa
- **Notifications and side panels.** Extensions that use them still run, but those parts don't do anything yet

## How it works

WebKit supports most of what an extension needs, but extensions made for Chrome expect a few things it doesn't have. Browsa fills those in with a small compatibility layer, without changing the extension's own files. The [full notes and test results](https://github.com/jmaorr/Browsa/blob/main/docs/web-extensions.md), failures included, are on GitHub.

You may not need as many extensions as before. Ad blocking, cookie banners, [custom styles](/guides/change-how-a-website-looks/), Picture in Picture and screenshots are all built in.

## Questions

### Can Safari use Chrome extensions?

Not from the Chrome Web Store. Safari has its own extensions, which come from the App Store. Browsa uses the same engine as Safari but adds the Chrome Web Store.

### Does 1Password work in Browsa?

Yes. The Chrome extension signs in, syncs, fills passwords and handles passkeys. It can also unlock with the 1Password app, once you add Browsa under Settings › Browser in 1Password.

### An extension I use isn't on the list. Will it work?

Probably. Add it from the Chrome Web Store and try it. If it doesn't work, [tell us on GitHub](https://github.com/jmaorr/Browsa/issues) or on [r/Browsa](https://www.reddit.com/r/Browsa/).
