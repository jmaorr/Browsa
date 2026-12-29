---
title: Change how any website looks with your own CSS
description: Use Boosts in Browsa to change a site's font and colour, hide the parts you don't want, or write your own CSS and scripts. With three examples you can copy.
answer: Boosts let you change how a website looks for you, every time you visit. You can swap the font or accent colour and hide things without any code, or write your own CSS and scripts beside the page.
date: 2026-12-22
order: 7
video: /media/whats-new/boosts.mp4
poster: /media/whats-new/boosts.webp
alt: A Boost panel beside a Notion page switches the font to Serif, picks a warm page colour, and starts Zap something to hide part of the page.
---
If you used Boosts in Arc, you already know the idea. Your Boosts from Arc aren't imported, but CSS you wrote there can be pasted in here.

## Make a Boost

1. Open the site you want to change.
2. Click the site menu in the address bar and choose Boost This Site.
3. Make your changes in the panel beside the page. You'll see them as you go.

## What you can change

- **Font.** System, Serif, Rounded or Mono.
- **Accent colour.** Browsa finds the site's own brand colour, across its links, buttons and highlights, and swaps it for yours. Text and photos keep their own colours.
- **Look.** Dark or Muted, for the whole page.
- **Zap.** Click anything on the page to hide it. It stays hidden next time.
- **CSS and scripts.** Write your own for everything else.

## Three examples to copy

Paste these into the CSS box. Sites are built differently, so you may need to change the names to match the one you're on. Right-click something and choose Inspect Element to find them. Turn on Web Inspector first, in Settings › Advanced.

Make long articles easier to read:

```
article p {
  max-width: 68ch;
  font-size: 1.15rem;
  line-height: 1.65;
}
```

Hide a sidebar and give the page its space back:

```
aside, [role="complementary"] {
  display: none !important;
}
```

Stop a header from following you down the page:

```
header {
  position: static !important;
}
```

## Share one

Export a Boost from its page in the Library and send the file to someone. They can bring it in with Import Boost. If it has a script in it, Browsa shows them the script before it runs for the first time.

There's one ready-made Boost, for LinkedIn. It gives you a wider, calmer feed, with the side column and promoted posts gone.

## Questions

### Can other people see my changes?

No. A Boost only changes what you see, and it's stored on your Mac. Nothing is sent to the site.

### Can a Boost script read my data on a site?

A script can see and change the page, so only run ones you understand or trust. It runs apart from the site's own JavaScript, so it can't use the site's code.

### Can I turn a Boost off without deleting it?

Yes. Use the site menu in the address bar, or press ⌘K and choose to turn the Boost on or off for this site.
