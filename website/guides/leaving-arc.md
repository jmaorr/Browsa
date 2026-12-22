---
title: Arc is shutting down: how to move to a new Mac browser
description: Arc shuts down on 22 December 2026. How to bring your Spaces, pinned tabs, folders and favourites to Browsa, what doesn't come across, and what to save first.
answer: Browsa can import your Arc Spaces, pinned and open tabs, folders, favourites, bookmarks and history from the files on your Mac. Keep Arc installed until you've done it, and save your passwords separately, because no import brings those across.
date: 2026-12-22
order: 1
poster: /media/whats-new/split-view.webp
---
The Browser Company [announced in October](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/) that Arc ends on 22 December 2026, and is pointing people to Dia, its AI browser. If you want to keep working the way Arc did, with Spaces and a sidebar, Browsa was built for that. It's a free, open source Mac browser, written in Swift on WebKit, the engine behind Safari.

## Before you start

1. **Leave Arc where it is.** Browsa reads Arc's own files on your Mac. If you delete Arc and its data first, there's nothing left to import.
2. **Save your passwords.** Browsa never reads them. If they're saved in Arc, export them to a password manager while Arc still opens.
3. **Copy anything you made inside Arc**, such as Easels, notes and the CSS in your Boosts. None of it is imported.

## Move your Spaces and tabs

1. [Download Browsa](/download/) and open it. It needs macOS 26 or later.
2. Choose Arc when Browsa offers to import. You can pick which Spaces to bring.
3. Check the sidebar. Your Spaces are there with their pinned tabs, folders and open tabs, and nothing starts loading until you click it.

To do it later, choose Import from Another Browser in Settings › General. Importing only reads Arc's files, so Arc is left as it was.

## What comes across

| From Arc | In Browsa |
|---|---|
| Spaces | Yes, as Spaces |
| Pinned tabs and folders | Yes, with folders inside folders kept |
| Open tabs | Yes |
| Favourites, bookmarks and history | Yes |
| Passwords and sign-ins | No. Use a password manager, and sign in to sites again |
| Extensions | No. Add them again from the Chrome Web Store |
| Boosts, Easels and notes | No |

## Where Arc's features are

| In Arc | In Browsa |
|---|---|
| Spaces and Profiles | Spaces, each with [its own profile](/guides/separate-work-and-personal-logins/) if you want one |
| Split View | Split View, with two or three pages side by side |
| Peek | [Glance](/how-to/look-at-a-link-with-glance/). Option-click a link |
| Little Arc | [Little Window](/how-to/open-links-in-a-little-window/). Turn it on in Settings › Tabs & Windows |
| Air Traffic Control | [Space Routing](/how-to/open-sites-in-the-right-space/). Turn it on in the Library |
| Boosts | [Boosts](/guides/change-how-a-website-looks/), with fonts, colours, Zap, CSS and scripts |
| Command bar | ⌘T, or ⌘K for tabs and commands together |
| Auto-archiving tabs | The same, and ⌘Y brings them back |
| Keyboard shortcuts | Arc's shortcuts are on from the start |

## What's different

- **It's WebKit, not Chromium.** Pages run on the same engine as Safari. Chrome extensions still install from the Chrome Web Store, and [these are the ones we've tested](/guides/chrome-extensions-on-webkit/).
- **It's for Apple devices.** There's a Mac app, and one for iPhone and iPad. There's no Windows version.
- **There's no built-in AI.** If you want an AI browser, Dia is the closer match. If you use a coding agent, [it can work in Browsa](/guides/let-claude-code-use-your-browser/).
- **It's open source.** The [code is on GitHub](https://github.com/jmaorr/Browsa) under the MIT license.

## Questions

### Can I still import after Arc has shut down?

Yes, as long as Arc's data is still on your Mac. Browsa reads the files directly and doesn't need Arc to be running or signed in.

### Will importing change anything in Arc?

No. Browsa only reads Arc's files and never writes to them.

### Can I get my tabs back out of Browsa?

Yes. Export Spaces, in Settings › Spaces, saves your favourites and every Space as a bookmarks file that other browsers can import.
