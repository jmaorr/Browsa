# Notify Me

Tells you with a macOS notification when a page changes the way you asked. Open it from the puzzle piece or ⌘K.

- **What you can ask for:** anything changes, words appear, words go away, a number drops to or reaches a limit, or a
  question in your own words. The last one uses Apple's on-device model and only shows when the Mac has it
  and the Smart Folders plugin, the switch for that model, is on.
- **Where it looks:** the whole page or one part you pick. A number needs a part, so it reads the right one.
- **How it looks:** `PageWatcher` loads the page out of sight every 15 minutes, hour or day, with its Space's sign-ins,
  one page at a time, and closes it again. Only while Browsa is open. A page that fails is tried less and less often,
  down to once a day. If the page lands on another site (a sign-in page, usually) that counts as a failure.
- **When it tells you:** the first look only learns how things are. After that, once each time the answer turns to yes.
- **Privacy:** watches are kept in `page-watches.json` beside Browsa's other files, and aren't synced. Private tabs can't
  be watched.

The rules are in `BrowserCore/PageWatch.swift`, with tests; the rest is in `Mac/Sources/Notify/`.
