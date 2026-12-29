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
WebKit CVEs, 21 are in the base, 2 are added by `fixes/`, 1 can't apply to Browsa and 6 could not be found.

"In" means a commit naming that Bugzilla number is an ancestor of the base (`git merge-base --is-ancestor`).
"Not found" means no public commit names the number, on `main` or on Apple's branches, and Bugzilla keeps the bug
private. The fix may be there under another number. It isn't known.

| CVE | Bugzilla | status | commit |
|---|---|---|---|
| CVE-2026-132361 | 325964 | not in; can't apply | Apple branch `cb84cd178e61`: turns on JIT Cage, which needs Apple's internal SDK, arm64e and private entitlements |
| CVE-2026-145416 | 326965 | in | `0c97c86f7381` |
| CVE-2026-145424 | 327580 | in (and in the previous base) | `dce5d978c4f3` |
| CVE-2026-145410 | 327526 | in | `149e85cfbde5` |
| CVE-2026-145409 | 333825 | not found | |
| CVE-2026-145377 | 328382 | in | `3b17ced8bba3` |
| CVE-2026-132415 | 333836 | not found | |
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
| CVE-2026-132514 | 333796 | not found | |
| CVE-2026-132411 | 326944 | in | `4e509132a854` |
| CVE-2026-132509 | 327883 | in | `fe8d8f2e0321` |
| CVE-2026-132408 | 333829 | not found | |
| CVE-2026-132406 | 327884 | in | `a7a8e0c8420b` |
| CVE-2026-145397 | 328215 | not in the base; added by `fixes/0001` | Apple branch `27dc19db0c9f` |
| CVE-2026-132452 | 327394 | in | `069e4b069429` |
| CVE-2026-132521 | 333832 | not found | |
| CVE-2026-132520 | 326842 | in | `68179f8ecc5e` |
| CVE-2026-132513 | 328459 | in | `2e9022f8ca52` |
| CVE-2026-145443 | 336615 | not found (27.3.1, Private Relay) | |

The same pages list three fixes outside WebKit:

- libxslt (CVE-2026-125350, bug 330608): Browsa uses the Mac's own libxslt, so macOS updates fix it.
- Safari Downloads (CVE-2026-132374): Safari's own code.
- BoringSSL (CVE-2026-114015, 27.3.1): pages load through the Mac's own networking, which macOS updates fix. But
  WebKit's libwebrtc carries its own copy of BoringSSL for calls, and Apple gives no bug number, so whether that copy
  needed the fix is not known.

## Fixes that are only on Apple's branch

Apple marks security fixes it hasn't published on `main` yet with `RC_REMOVE_SEC_ACCEL_4`. Besides the two added in
`fixes/`, these are on `safari-7626.1.17.x` and have no commit on `main` with the same title or bug number. Apple's
Safari 27.3 list doesn't name them. They are not in Browsa's WebKit:

| Apple branch commit | Bugzilla | what |
|---|---|---|
| `9d18db3ff7e` | 328345 | a script's source buffer used after it was freed, from a JIT compiler thread |
| `fc326d544a8` | none given | video text track cues used after they were freed |
| `862f9cb3372` | 329647 | a video layer for camera or call streams freed while another thread uses it |
| `8950629a608` | 326859 | accessibility: table rows used after they were freed |
| `359e43e1fd4` | 330075 | accessibility: live regions used after they were freed |
| `8eec26a9374` | 329503 | JavaScriptCore's weak values cleared without the lock |

Three more on that list are already fixed in the base in another way: 326754 (input type), 327406 (audio ring
buffer) and 328609 (audio latency).

They should reach `main` over the next weeks, so look for them at the next update.

## What was checked on the two builds

On a Mac with macOS 26.7.3, 29 December 2026:

- Both builds passed the checks in `build-release-webkit.sh`.
- **Layout tests, macOS 26 build:** 2,692 tests (inline, flexbox, multi-column and table layout, IndexedDB, `js/dom`).
  Eight failed, all from this Mac's setup: six print Sydney time where Pacific is expected, and two print part of the
  folder path because the home folder's name has a dot in it. Three that WebKit expects to fail passed.
- **The two added fixes:** the web archive location test fails on the 1.4.x engine and passes on the macOS 26 build. The
  WebAssembly test passes on both builds, but it also passes on the 1.4.x engine, so it doesn't prove that fix.
- **The dropped `::first-line` fix:** its own test passes without it.
- **Call audio:** two recorded calls replayed silently through the 1.4.x engine and both new ones give identical files.

The macOS 27 build could not be tested with pages here. It calls macOS 27 functions and stops at launch on 26.
Nobody has run Browsa itself on either build yet.

## Doing this again

1. Clone without file contents, which takes about three minutes instead of ten or more:
   `git clone --filter=blob:none --no-checkout --single-branch --branch main https://github.com/WebKit/WebKit.git <folder>`.
   Fetch the newest `safari-76xx.*` branches into it too: Apple's branch names the bug when `main` doesn't.
2. Dump `git log` once with full messages and search that for every Bugzilla number on Apple's pages. One `git log
   --grep` per number takes minutes each. Match `show_bug.cgi?id=<number>` near the top of the message, because
   numbers like `327266@main` are commit identifiers, not bugs.
3. Pick a commit after the last fix, check it on https://build.webkit.org, and look for later reverts of it.
4. For fixes only on Apple's branch, cherry-pick them into `fixes/` and take off the `RC_REMOVE_SEC_ACCEL` guards,
   which `main` doesn't define. Drop them when `main` has them.
