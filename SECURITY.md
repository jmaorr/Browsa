# Security policy

## Reporting a vulnerability

Please report security problems privately. Don't open a public issue or pull request for one.

Email [hello@orriginal.me](mailto:hello@orriginal.me) with "Browsa security" in the subject, and include:

- what an attacker could do, and what they would need first
- the app or service affected, its version, and your macOS or iOS version
- the steps to reproduce it, with a small test page or proof of concept if you have one
- whether it is already public, or has been reported to anyone else
- how you'd like to be credited, if at all

Leave out real passwords, tokens and other people's data. If you need to send something sensitive, ask in your first
email how to do that.

Browsa is a small project, so there is no guaranteed response time and no paid bug bounty. Please allow a reasonable
time for a fix to reach people before you publish the details.

## Supported versions

Security fixes go into the newest release of each app. Older versions don't get separate fixes, so update before
you report a problem if you can.

- **Mac:** the newest version from [browsa.app](https://browsa.app/download/)
- **iPhone and iPad:** the newest version on the App Store

Forks and builds other people have changed are looked after by whoever publishes them.

## What to report

Examples of problems we want to hear about:

- a web page reaching data, files or controls it shouldn't, or getting around a permission question
- the address bar or connection details showing the wrong site
- data leaking between profiles, or private browsing leaving data behind
- an extension or Boost doing more than it was allowed to
- a web page or another program using the Mac app's local agent server without its token
- one account reaching another's data through Browsa Sync, or a sign-in token being exposed
- a way to tamper with app updates or the content-blocking rules
- a vulnerability in browsa.app, or in Browsa's own changes to WebKit

Sync isn't end-to-end encrypted. That is a known limit, described in the
[privacy policy](https://browsa.app/privacy/), and not a vulnerability by itself.

### Problems in other projects

- **WebKit:** if it also happens in Safari, report it to [Apple](https://security.apple.com) or the
  [WebKit project](https://webkit.org/security-policy/). Tell us too if Browsa needs to act.
- **Extensions and websites:** report it to their developer, unless Browsa is what makes the problem possible.

An ad that gets through, a site that breaks or a crash with no security effect is an ordinary bug.
[Open an issue](https://github.com/jmaorr/Browsa/issues) for those.

## Testing safely

Use your own devices, accounts and data. Don't access or change anyone else's data, disrupt the sync server or
website, or use social engineering. If you come across someone else's data, stop and report it without keeping a copy.
