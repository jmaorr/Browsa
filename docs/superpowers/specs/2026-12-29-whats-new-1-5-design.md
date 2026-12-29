# What's New in Browsa 1.5: the page, the card and the clips

## What it's for

1.5 is the biggest Mac update so far. People updating should see what's possible, then go and set up what they like.
Nothing is changed on the page itself: each part has one button to the place where you do it.

## The page

A native tab at `browsa://whats-new`, shipped in the app so it works offline and always describes the version it's in.
It never opens by itself. The card, Help › What's New and the command bar open it.

| Part | Picture | Button goes to |
|---|---|---|
| New layouts | The window rearranging itself, live | Settings › Appearance |
| Your own app icon | The icon's liquid, live, changing colour | The App Icon window |
| Richer Space themes | Clip: the theme editor, and the window taking each colour | Settings › Spaces |
| New plugins | Clip: Scratchpad and Smart Folders | Library |
| Lighter with lots of tabs | Clip: the Performance panel as tabs give their memory back | Settings › Tabs |
| Tighter security | Clip: the lock, the question, the extension | Settings › Privacy |
| Also in 1.5 | A short list | |

Pictures move only on screen in the window in front, and hold still with Reduce Motion.

## The card

The announcement card at the foot of the sidebar, with one button that opens the page. With tabs on top or a collapsed
sidebar it sits over the page's bottom corner. It's published from `website/public/mac/announcements.json` with
`minVersion` 1.5, so it goes out with the website, after the app.

Its film is `1-5-card.mp4`: the standard icon in its own orange and green, the liquid moving, 16 seconds with no cut.
With Reduce Motion the card is only words. It waits a second and a half after launch, until the window has settled.

## The clips

Made with `website/scripts/whats-new-anim` like the others: 1600 × 1000, 30 frames a second, silent, looping. All six
go on the website. The page in the app uses the last four, and its own live parts for the first two.

1. **Layouts** (10 s). One window, one page. The pointer picks Traditional: the tabs lift out of the sidebar and settle
   across the top. Then Floating: the address bar drops over the page. Then back, so it loops.
2. **App icon** (8 s). The icon large, its liquid turning. The colour changes twice, then it's stopped at a moment
   and drops into the Dock.
3. **Space themes** (12 s). The theme editor, close up: one colour dragged round the wheel, a second and a third added,
   then three of the ready blends, and one colour of the last pulled somewhere new. The window takes each as it comes.
   Grain slides up. A swipe shows the next Space in its own theme.
4. **Plugins** (11 s). An article; Scratchpad opens beside it and a line is typed. Then a loose handful of tabs gathers
   into a folder, which names itself and takes an icon.
5. **Tabs at rest** (11 s). The Performance panel while an hour goes by. Each tab you haven't looked at reaches the hour,
   its bar empties and it leaves the list, and the memory chart steps down. Then the whole window: every tab is still in
   the sidebar, and a click loads one again. The minutes beside each name, and the blue bar, are drawn for the film; the
   rest is the app's own panel. (The first cut fanned the pages out behind the window, which looked like many windows.)
6. **Security** (9 s). An address with no encryption: Browsa asks first. Then an extension that sees nothing until it's
   clicked.

## What has to be true first

- **WebKit.** The security part should also say that 1.5 carries Apple's latest WebKit security fixes. It can't yet:
  the WebKit in releases is from 13 November 2026, before Safari 27.3 and 27.3.1. Add the line once a newer one is
  built, checked against Apple's lists and in the release.
- **Performance.** The page only says what tab unloading does. Any number needs measuring on the release build.

## On release day

The words are written: `docs/release-notes/mac/1.5.md`, eight drafts in `website/whats-new`, the card, and the pages that
described 1.4 (Mac, developers, privacy, and the Library drawing). The pages describe 1.5 as soon as they're deployed, so
**don't deploy the website from a branch with these changes until 1.5 is out.** Then, with the steps in
`docs/mac-releases.md`:

- Date the eight entries and take off `draft: true`.
- Change "Last updated" on the privacy page to the day it's deployed.
- Add the WebKit line to the notes, the page in the app and the Tighter security entry, if it's true by then.
- Handoff isn't in the notes, since nobody has tried it between two devices. The privacy page covers it, because it's on.
