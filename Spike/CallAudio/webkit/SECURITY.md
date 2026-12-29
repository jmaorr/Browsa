# Which Apple security fixes Browsa's WebKit has

Checked 29 December 2026 for the base in `WEBKIT_BASE`: `8a14478fe145`, 331540@main, 23 December 2026.

## Why this base

- **A commit on `main`, not a Safari branch.** Safari 27.3 is built from the `safari-7626.1.17.x` branches. They left
  `main` on 14 September 2026, two months before Browsa's previous base (13 November), so moving there would take
  WebKit backwards and Browsa's patch with it.
- **23 December, not the newest commit.** It's after the last CVE fix that landed on `main` (331449) and after two more
  of Apple's branch fixes (331528 and 331538). Large layout and font changes were landing in the days after it.
- **Healthy on WebKit's own bots.** The macOS 15 and macOS 27 release builds passed around it, and the layout test
  failures were at their usual count. The macOS 26 bot fails to compile many commits in this range on
  `WKSharingServicePickerDelegate.swift`, a Swift error this Mac's Xcode 27.2 doesn't have.

## The CVEs in Safari 27.3 and 27.3.1

Apple's lists: [27.3](https://support.apple.com/en-us/150149), [27.3.1](https://support.apple.com/en-us/150293). Of the 30
WebKit CVEs, 21 are in the base, 2 are added by `fixes/`, 1 can't apply to Browsa and 6 can't be matched to a commit
by number. "The six that can't be matched" below says what is known about those.

"In" means a commit naming that Bugzilla number is an ancestor of the base (`git merge-base --is-ancestor`).
"No match" means no public commit names the number, on `main` or on Apple's branches, and Bugzilla keeps the bug
private.

| CVE | Bugzilla | status | commit |
|---|---|---|---|
| CVE-2026-132361 | 325964 | not in; can't apply | Apple branch `cb84cd178e61`: turns on JIT Cage, which needs Apple's internal SDK, arm64e and private entitlements |
| CVE-2026-145416 | 326965 | in | `0c97c86f7381` |
| CVE-2026-145424 | 327580 | in (and in the previous base) | `dce5d978c4f3` |
| CVE-2026-145410 | 327526 | in | `149e85cfbde5` |
| CVE-2026-145409 | 333825 | no match | |
| CVE-2026-145377 | 328382 | in | `3b17ced8bba3` |
| CVE-2026-132415 | 333836 | no match | |
| CVE-2026-145407 | 327593 | in | `b91ba3526172` |
| CVE-2026-145405 | 327266 | in | `40cdc16ae280` |
| CVE-2026-145406 | 329816 | not in the base; added by `fixes/0002` | Apple branch `c33ed3e84f2a` |
| CVE-2026-145404 | 327595 | in | `ac1cb949762e` |
| CVE-2026-132528 | 327865 | in | `8e8d0f676d94` |
| CVE-2026-132525 | 328360 | in | `555786fe4057` |
| CVE-2026-132522 | 327879 | in | `ade2a7689914` |
| CVE-2026-132519 | 328108 | in | `e018f67a7d8c` |
| CVE-2026-132512 | 326635 | in | `2ee0ec7e0675` |
| CVE-2026-132518 | 327322 | in | `d58828788190` |
| CVE-2026-132517 | 328019 | in | `f3acff8910f3` |
| CVE-2026-132515 | 328534 | in | `41076c071c73` |
| CVE-2026-132514 | 333796 | no match; probably added by `fixes/0010` | Apple branch `1bd28882166` |
| CVE-2026-132411 | 326944 | in | `4e509132a854` |
| CVE-2026-132509 | 327883 | in | `fe8d8f2e0321` |
| CVE-2026-132408 | 333829 | no match | |
| CVE-2026-132406 | 327884 | in | `a7a8e0c8420b` |
| CVE-2026-145397 | 328215 | not in the base; added by `fixes/0001` | Apple branch `27dc19db0c9f` |
| CVE-2026-132452 | 327394 | in | `069e4b069429` |
| CVE-2026-132521 | 333832 | no match | |
| CVE-2026-132520 | 326842 | in | `68179f8ecc5e` |
| CVE-2026-132513 | 328459 | in | `2e9022f8ca52` |
| CVE-2026-145443 | 336615 | no match; probably in (27.3.1, Private Relay) | `62b699c9171` |

The same pages list three fixes outside WebKit:

- libxslt (CVE-2026-125350, bug 330608): Browsa uses the Mac's own libxslt, so macOS updates fix it.
- Safari Downloads (CVE-2026-132374): Safari's own code.
- BoringSSL (CVE-2026-114015, 27.3.1): pages load through the Mac's own networking, which macOS updates fix. But
  WebKit's libwebrtc carries its own copy of BoringSSL for calls, and Apple gives no bug number, so whether that copy
  needed the fix is not known.

## The six that can't be matched

- **Five numbers filed on one day** (333796, 333825, 333829, 333832, 333836). All were filed within about three hours on
  1 December 2026. The last code change on Apple's branch before 27.3 shipped was on 19 November, so the fixes were
  already written and the numbers are paperwork added later. Whatever they fix is one of the branch's earlier commits,
  and every security fix found there is now either in the base or in `fixes/` (next section).
  - 333796 (CVE-2026-132514, type confusion) is probably `1bd28882166`, now `fixes/0010`: it's the only type check among
    the branch-only fixes.
  - The other four can't be told apart. Apple only says "use-after-free".
- **336615** (CVE-2026-145443, Private Relay, 27.3.1). Apple's branches had two WebKit code changes just before 27.3.1:
  `62b699c9171` (WebTransport, bug 321065), which the base has, and `669fce73f5f9` (bug 321381), which only affects code
  running inside Safari itself. The first is probably the fix.

This is reasoning from dates and code, not something Apple has confirmed.

## Fixes that are only on Apple's branch

All 744 commits on `safari-7626.1.17.x` since it left `main` were compared with the base, by bug number, title and
code. Looking only at commits with Apple's `RC_REMOVE_SEC_ACCEL` guards isn't enough: five of these eleven don't have one.
Eleven security fixes were missing and are now in `fixes/`, always on:

| fix | Apple branch commit | Bugzilla |
|---|---|---|
| `0003` DNS prefetch ignores the allowed hosts | `34e876c1291` | none given |
| `0004` text track cues use-after-free | `fc326d544a8` | none given |
| `0005` accessibility table rows use-after-free | `8950629a608` | 326859 |
| `0006` accessibility live regions use-after-free | `359e43e1fd4` | 330075 |
| `0007` web extension reads another profile's cookies | `071870af5f1` | 327300 |
| `0008` WebGL texture from uninitialised memory | `c4a17e4ced6` | 323067 |
| `0009` content rule redirects to `javascript:` | `35f56193fd0` | 327283 |
| `0010` background image on the wrong renderer type | `1bd28882166` | 291846 |
| `0011` Permissions Policy parser bypass | `e941e471651` | 313137 |
| `0012` script buffer used after it was freed | `9d18db3ff7e` | 328345 |
| `0013` 3D model reads other files | `0aca8496330` | 323391 |

Where `main` had moved on, the patch's message says what was adapted.

Already in the base in another form, so not added: `4ff82513382` (image copy), `d150b23755f` (content rule list),
`8eec26a9374` (JavaScriptCore's weak values), `862f9cb3372` (video layer for camera and call streams), `d0f9f7b7f73`
(radio button), and bugs 326754, 327406 and 328609. `1ee21f5e6e5` was reverted by Apple on its own branch
(`06f2cf6106a`).

The eleven should reach `main` over the next weeks, so look for them at the next update.

## What was checked on the two builds

On a Mac with macOS 26.7.3, 29 December 2026, on builds of `57fd4b1b21a` (`WEBKIT_COMMIT`). "Before" is the same base
with only `0001` and `0002`.

- Both builds passed the checks in `build-release-webkit.sh`.
- **Layout tests, macOS 26 build:** 7,448 tests: inline, flexbox, multi-column and table layout, IndexedDB, `js/dom`,
  and the areas the fixes touch (accessibility, captions, content rules, permissions, WebGL, security, web fonts, SVG).
  Fifteen failed:
  - Eight in layout and IndexedDB, which failed before too: six print Sydney time where Pacific is expected, two print
    part of the folder path because the home folder's name has a dot in it.
  - Six accessibility date and time field tests, with the same output before. Four show Australian dates and times
    where American ones are expected. Two time out, and the reason wasn't looked into.
  - The test for `0004`, below.
- **Nothing that passed before fails now** in the 4,757 tests run on both.
- **Fixes shown to work by their tests:** `0002` (fails on the 1.4.x engine, passes now), `0005` (crashed the page
  before, passes now) and `0011` (two tests failed before, pass now).
- **`0013`:** its layout test is skipped on Macs. The file check, compiled by itself, refused Apple's five bad sample
  models and allowed models with everything inside. It's in the macOS 27 build; `<model>` is off in the macOS 26 one.
- **Fixes in the build but not shown to work:**
  - `0001` and `0006`: their tests pass, but also pass without the fix.
  - `0004`: its test can't get as far as the bug. It relies on an event handler inside a caption, which `main` has
    removed since 8 December (`c43313910da`), before and after the fix alike.
  - `0008`: a WebGL page made for this was refused with an error before it reached the faulty code, before and after.
    Apple's own test is part of ANGLE's suite, which wasn't built.
  - `0003`, `0007` and `0009`: their tests are in TestWebKitAPI, which wasn't run.
  - `0010` and `0012`: no test was run for them. Apple says the race in `0012` can't be reproduced reliably.
- **The dropped `::first-line` fix:** its own test passes without it.
- **Call audio:** two recorded calls replayed silently through the 1.4.x engine and both new ones give identical files.

The macOS 27 build could not be tested with pages here. It calls macOS 27 functions and stops at launch on 26.
Browsa 1.5 runs on the macOS 26 build. Nobody has run it on the macOS 27 one yet.

## Doing this again

1. Clone without file contents, which takes about three minutes instead of ten or more:
   `git clone --filter=blob:none --no-checkout --single-branch --branch main https://github.com/WebKit/WebKit.git <folder>`.
   Fetch the newest `safari-76xx.*` branches into it too: Apple's branch names the bug when `main` doesn't.
2. Dump `git log` once with full messages and search that for every Bugzilla number on Apple's pages. One `git log
   --grep` per number takes minutes each. Match `show_bug.cgi?id=<number>` near the top of the message, because
   numbers like `327266@main` are commit identifiers, not bugs.
3. Pick a commit after the last fix, check it on https://build.webkit.org, and look for later reverts of it.
4. Compare every commit on Apple's branch with the base, not only the ones with a CVE number or a guard. Search the
   base's code for each one that has no match, because `main` often has the same fix written differently.
5. For fixes only on Apple's branch, cherry-pick them into `fixes/` and take off the `RC_REMOVE_SEC_ACCEL` guards,
   which `main` doesn't define. Drop them when `main` has them.
