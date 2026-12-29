# How we decide what goes into Browsa

For anyone building something for Browsa, before they start and again before they ask for a review. It covers how we
judge a change, and when it's finished.

## Before you build

- **Agree on the idea first.** Open an issue with a few lines on what someone could do that they can't now, and a rough
  picture if it's visible. Wait for a reply before building anything big.
- **One feature in each pull request.** If the description needs a list of features, it's several pull requests.
- **Say what it replaces.** The best change often takes something away. If two things now do the same job, choose one.

## How it should look and feel

- **Calm by default.** Movement has to tell you something: where a tab went, or that a page is loading. Hovering lights
  a control up. It doesn't make it grow, spin or push its neighbours.
- **It looks like it was always there.** Sidebars and panels lie flat on the window, and the page is the one raised
  surface. No boxes inside boxes. Look for the control, spacing, corner and colour Browsa already uses before you make
  a new one.
- **Nothing clipped.** Shadows, glass and hovers stay whole inside their own row, at every size. Lists fade at their
  ends.
- **Movement is one piece.** Things that move together share a spring from `Motion`, can be turned round half way, and
  respect Reduce Motion.
- **Things stay where people put them.** Moving one tab never moves another, and nothing slides out from
  under the pointer.
- **Show the real thing.** Prefer a live picture of the window to a drawing of it, and let people see a result where it
  happens.

## What belongs in the browser, and what's a plugin

- **The core is for everyone.** Tabs, Spaces, the address bar, privacy and speed.
- **If only some people want it, it's a plugin** in the Library, off until it's turned on. Your name goes on it.
- **Anything that uses AI is a plugin**, off by default, named for what it does. The feature it helps still works
  without it, and Browsa never suggests turning it on.
- **Few settings.** Choose a good default first. Add a setting only when people would really choose differently.
- **Only what works today.** No tabs, buttons or code paths for a feature that isn't in the build.

## Light on the Mac

- Nothing redraws, polls or runs a timer when nothing is changing, or when the window can't be seen.
- Pointing at one tab redraws that tab, not the list.
- No masks or live effects over a web page. They cost on every scroll and every video.
- If it could affect speed or memory, measure before and after, and put the numbers in the pull request.

## Private and safe

- Ask before giving a site, an extension or an agent something new, and say what in plain words.
- Say in the pull request if your change contacts a new service or keeps new data. The
  [privacy policy](https://browsa.app/privacy/) has to say so too.

## Before you ask for a review

Use it for a day in your own browsing. Most problems show up in ordinary use, not in a quick look. Then try:

- light and dark, and a Space with a strong colour
- Liquid Glass on and off
- tabs in the sidebar, collapsed, and across the top
- a narrow window, and a full-screen one
- no tabs, and far too many
- with Reduce Motion on, and with only the keyboard
- doing it twice quickly, changing your mind half way, and pressing Escape
- quitting and opening Browsa again
- private windows, more than one window, and more than one Space

AI tools are fine; we use them too. Read what they wrote, and use what they made, before anyone else has to.

Then say in the pull request **what you didn't test**. Nobody has every device, and an honest gap is easy to fill. A
hidden one is found by the people who use Browsa.

## The words

Buttons, settings and notes are short and plain, the way you'd tell a friend. Say what something does, not how it was
built or how good it is.

## When these pull against each other

They will. Say which one you gave up and why, and we'll talk about it. A good idea can still be a no if it makes Browsa
slower, busier or heavier for everyone, and that's not a verdict on the work.
