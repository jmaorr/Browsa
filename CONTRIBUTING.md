# Contributing to Browsa

Issues and pull requests are welcome, for the Mac app, the iPhone and iPad app, the website and the docs.
Everyone taking part is expected to follow the [code of conduct](CODE_OF_CONDUCT.md).

## Reporting a bug

[Search the open issues](https://github.com/jmaorr/Browsa/issues) first, then open a new one with:

- the app (Mac, or iPhone and iPad) and its version
- your macOS or iOS version, and your device
- the steps that cause it, what you expected and what happened instead
- the site's address, if it happens on one site, and whether it also happens in Safari
- any extensions or Boosts that are on, and whether it still happens with them off

A screenshot or short recording helps. Check it for private tabs, addresses and account details first: issues are
public.

**Don't report a security problem in an issue.** Follow the [security policy](SECURITY.md) instead. For
accessibility problems, see [ACCESSIBILITY.md](ACCESSIBILITY.md).

## What we care about

These are the things we weigh when we decide what goes into Browsa, and how it should look and work. Before you build
something, read [how we decide what goes into Browsa](docs/design-principles.md) too: it says what makes a plugin, how
things should look and move, and what to try before you ask for a review.

- **Speed.** Opening the app, switching tabs and typing an address should feel instant. New work shouldn't make them slower, and nothing should hold up the interface while it loads.
- **A small footprint.** Browsa should be light on memory, battery and disk space. Use what the system and WebKit already offer before adding a dependency, and don't run anything in the background that isn't needed. A feature that's turned off should cost next to nothing.
- **At home on the device.** Browsa for Mac should feel like a Mac app, and the iPhone and iPad app should feel made for those devices. Use the system's own controls, materials, menus, gestures and shortcuts where they fit. Share code between the apps, but don't force the same layout on both.
- **A look of its own.** Native doesn't have to mean plain. Browsa is calm, with soft Space colours over the system’s materials, and small details made with care. Reuse the colours and motion already in the app before inventing new ones.
- **The page comes first.** Controls stay out of the way until they're needed. Tools sit beside the page rather than on top of it where they can, and nothing asks for attention without a good reason.
- **Your choice, especially with AI.** People decide what they want to use. Extra features should be optional and easy to turn off again. Anything that uses AI stays off until someone turns it on, and says plainly what it can see and where that goes. Browsa should be just as good without it, and shouldn't nag people to try it.
- **Private from the start.** No analytics and no advertising. Browsing data stays on the device unless someone chooses otherwise, such as by turning on Sync.

Sometimes these pull against each other. If your change trades one for another, say so in the pull request and explain why it's worth it. A useful feature can still be a no if it makes Browsa slower, heavier or busier for everyone.

## Suggesting a feature

Open an issue that describes what you're trying to do, not only the control you'd add.
[`docs/features.md`](docs/features.md) lists what the released Mac app already does. For anything large, waiting for a
reply before building it can prevent working on something that isn't used.

## Setting up to work on the code

**Just want to use Browsa?** You don't need any of this. [Download the app](https://browsa.app/download/) instead.
You don't need it to report a bug or suggest a feature either.

To change the apps' code and try the result, you need a Mac with:

- Xcode 27.2 or later, Apple's free tool for building apps
- the iOS 27.2 SDK, if you're working on the iPhone and iPad app
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), which creates the Xcode project from `project.yml`

In your copy of the repository, run:

```sh
brew install xcodegen
xcodegen
open Browsa.xcodeproj
```

In Xcode, pick what to build: `Browsa` is the iPhone and iPad app, and `BrowsaMac` is the Mac app. To run a signed
build, use your own Apple developer team and bundle identifiers, as the [README](README.md#build) explains. Keep those
changes out of your pull request.

Don't change project settings in Xcode: `Browsa.xcodeproj` is generated and ignored by git, so they would be lost.
Change `project.yml` instead, then run `xcodegen` again.

The [README](README.md#whats-in-this-repo) says what each folder is for. Code that both apps need belongs in
`Packages/BrowserKit`.

## Making a change

1. Fork the repository and make a branch from `main`.
2. Keep to one fix or feature. Leave unrelated tidying for another pull request.
3. Add or update tests when you change logic in `Packages/BrowserKit` or `sync/`.
4. Update the docs if what they describe has changed.

A few conventions:

- Write comments and docs in plain English, for a reader who wasn't there.
- If a change could affect speed or memory, measure before and after, and put the numbers in the pull request.
- Give icon-only controls an accessibility label, and make sure new animations respect Reduce Motion.
- If you add third-party code or assets, say where they came from and include their license.
- Never commit passwords, tokens, signing files or personal browsing data.

## Checking it

Run the checks for the parts you changed. CI is started by hand, so don't count on it to catch a problem.

Shared code:

```sh
cd Packages/BrowserKit && swift test
```

The Mac app, compiled without installing anything:

```sh
xcodegen
xcodebuild build -project Browsa.xcodeproj -scheme BrowsaMac -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath .build/check CODE_SIGNING_ALLOWED=NO
```

The iPhone and iPad app:

```sh
xcodegen
xcodebuild build -project Browsa.xcodeproj -scheme Browsa \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

The sync server:

```sh
cd sync && npm install && npm run typecheck && npm test
```

Then try the change in the app itself, going through
[what to try before a review](docs/design-principles.md#before-you-ask-for-a-review). The
[README](README.md#ui-tests) covers the iPhone app's UI tests.

## Opening a pull request

Say what changed, why, and how you tested it, including the devices and system versions you used. Link the issue if
there is one. For a visible change, add before and after screenshots or a short recording.

If you used an AI tool, that's fine, but read and test the result yourself. You're responsible for what you submit.

Pull requests are squash-merged, so the title becomes the commit subject. Make it say what changed, starting with
`Mac:` or `iOS:` if it affects only one app. The maintainer decides what is merged and when it is released.

## License

Unless you say otherwise, contributions are made under the license of the part they change: the
[MIT license](LICENSE) for Browsa's own code, and GPL 3.0 for `tools/filter-rules`. Only submit work you have the
right to share.
