---
title: Block ads, trackers and cookie banners without an extension
description: Browsa blocks ads and trackers, skips YouTube ads, declines cookie banners and cleans links from the start. What each part does and how to turn it off for one site.
answer: Browsa has ad and tracker blocking built in and switched on from the start, so there's no extension to install. It also declines cookie banners for you, skips ads on YouTube and takes tracking tags off links.
date: 2026-12-22
order: 6
poster: /media/bento/verge-clean.jpg
---
## What's blocked

| | What Browsa does |
|---|---|
| Ads and trackers | Blocks them before the page draws, using AdGuard's filter lists |
| YouTube ads | Skips them, without the blank wait |
| Cookie banners | Says no for you and closes them, using DuckDuckGo's open source Autoconsent |
| Links | Removes tracking tags such as `utm_source` and `fbclid` |
| Your data | Sends Global Privacy Control, which asks sites not to sell or share it |

It all happens on your device. The filter lists are downloaded, but the pages you visit are never sent anywhere to be checked.

## If a site looks broken

Blocking sometimes takes out something a page needs.

1. Click the site menu in the address bar.
2. Click **Block Ads and Trackers** to take the tick off.

The page reloads by itself. The site stays that way until you change it, and everything else is still blocked. To turn off one part everywhere, such as cookie banners, go to Settings › Privacy.

## Why build it in

An ad blocking extension has to be able to read and change every page you visit. When blocking is part of the browser, you don't have to give anyone else that access. It also runs before a page draws, so ads don't flash up and disappear.

You can still use an extension if you prefer. uBlock Origin Lite is [one of the ones we've tested](/guides/chrome-extensions-on-webkit/).

## What it can't do

- **YouTube changes often.** We test against it, but there may be times when an ad gets through before we catch up.
- **Ads that are part of the content stay.** A sponsor read out in a video, or a sponsored article, isn't something a filter list can spot.
- **It isn't a VPN.** Sites and your internet provider can still see your IP address.

## Questions

### Does it work on iPhone and iPad?

Yes. Browsa on iPhone and iPad blocks ads and trackers, declines cookie banners and cleans links too.

### Does declining cookie banners sign me out of anything?

No. It turns down optional cookies, using the site's own banner. The cookies that keep you signed in aren't affected.

### Does Browsa make money from ads or data?

No. It has no advertising and no analytics. It's free and open source, and the [privacy policy](/privacy/) lists every service it talks to.
