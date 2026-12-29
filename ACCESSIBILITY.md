# Accessibility

We want Browsa to work for people who use assistive technology or change how their device looks, moves or is
controlled. It isn't there yet everywhere. This page says what is in place, what we know is missing and how to tell
us about a barrier.

Browsa hasn't had a formal accessibility audit, and we don't claim that it conforms to WCAG or any other standard.

## What this covers

- Browsa for Mac, on macOS 26 or later
- Browsa for iPhone and iPad, on iOS or iPadOS 26 or later
- the [browsa.app](https://browsa.app) website

Web pages you visit are the responsibility of the people who make them. If a page works with assistive technology in
Safari but not in Browsa, though, we want to know.

## What's in place

- **VoiceOver:** many icon-only controls have labels. Some gestures have VoiceOver actions as well, such as
  switching tabs from the iPhone's address bar and closing a tab in the tab grid.
- **Keyboard:** the Mac app has shortcuts for its main actions. You can change them in Settings › Shortcuts, or
  choose Arc's, Chrome's or Safari's set. The iPhone and iPad app supports shortcuts from a hardware keyboard.
- **Reduce Motion:** the main interface animations in both apps become shorter and simpler when it is on.
- **Zoom:** both apps can make a page's content larger or smaller.
- **Reader:** both apps can show an article without the clutter around it.

## Known limitations

- VoiceOver, Voice Control, Switch Control and Full Keyboard Access haven't been tested systematically. Some
  controls may lack a clear label, or be hard to reach without a pointer or touch.
- Much of the Mac app's interface text has a fixed size. Page zoom doesn't change it.
- The iPhone and iPad app hasn't been checked throughout at the larger text sizes.
- Browsa's own interface has no specific adjustments for Increase Contrast, Reduce Transparency or Differentiate
  Without Color, beyond what the system's controls do themselves.
- Some Mac controls appear only when the pointer is over them.
- Not every animation has been checked with Reduce Motion.
- The interface of both apps is only in English.

## Reporting a barrier

[Open an issue](https://github.com/jmaorr/Browsa/issues/new) and start the title with "Accessibility:". If you'd
rather not post publicly, email [hello@orriginal.me](mailto:hello@orriginal.me).

It helps to include:

- what you were trying to do, and what got in the way
- the app and its version, your device, and your macOS or iOS version
- the assistive technology or accessibility settings you use
- the page's address, if it happens on one site

You don't need to know the cause or suggest a fix, and you don't need to share anything about your health or
disability. Browsa is a small project and can't promise a date for a fix, but a barrier that stops someone from using
the app is a bug, not a feature request.

## Contributing

When you change the interface, please:

- give every icon-only control a clear label
- offer a VoiceOver action or a visible control for anything done with a swipe, drag, hover or long press
- try it with VoiceOver, with the keyboard alone and with Reduce Motion on
- don't use colour as the only way to show something
- check it in light and dark, and with larger text on iPhone and iPad

[CONTRIBUTING.md](CONTRIBUTING.md) and [how we decide what goes into Browsa](docs/design-principles.md) cover the
rest. Keep this page honest: if your change fixes a limitation listed here, or adds one, update it in the same pull
request.
