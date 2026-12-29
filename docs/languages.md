# Languages

The Mac app's text is in one catalogue, `Mac/Resources/Localizable.xcstrings`. It also covers the text in
`Packages/BrowserKit`, because `String(localized:)` there looks in the app's own bundle. A text with no translation shows
in English; brand names are left out on purpose.

| language | state |
|---|---|
| English: US, UK, Australia, Canada | done (US spelling in `en`, British spelling in the other three) |
| Dutch, German, French (France, Canada), Spanish (Spain, Latin America), Portuguese (Brazil, Portugal), Italian | translated, not yet read by a native speaker |
| Swedish, Norwegian, Danish, Finnish, Polish, Lithuanian, Latvian, Estonian, Russian, Turkish | same |
| Chinese (Simplified, Traditional), Japanese, Korean, Hindi, Bengali, Thai, Vietnamese, Indonesian, Malay, Filipino | same |
| Arabic | same; the window mirrors |

People pick a language in Settings › General › Language, or leave it on System. It changes when Browsa restarts. The
questions macOS asks for Browsa (camera, microphone, location…) are in `Mac/Resources/InfoPlist.xcstrings`.

The iPhone app isn't translatable yet.

## Writing text in the app

- SwiftUI's `Text("…")`, `Button("…")` and the like are translated by themselves. Anywhere else, write
  `String(localized: "…")`.
- Keep whole sentences together: word order differs between languages.
- Put ports, error codes and other numbers that aren't amounts in as `String(number)`, or they show as "3,000".
- One English word with two meanings needs two English texts ("Muted" for a colour, "Sound off" for a site): the
  catalogue has one translation for each text.
- Never compare with translated text, or save it: keep an English value for the code and a title for the screen.

## Right to left (Arabic)

The window mirrors: the sidebar goes on the right. SwiftUI mirrors what it draws, but not what it measures or where the
pointer is. `Mac/Sources/Support/ReadingDirection.swift` turns those round, once, where they come in. It also switches the mirroring
on as Browsa starts, because macOS only does that when the whole Mac is in such a language. Use
`chevron.backward`, `chevron.forward`, `sidebar.leading` and `sidebar.trailing` rather than left and right.

## Trying it

Start a build with these arguments:

- another language: `-AppleLanguages "(nl)"`
- right to left, in any language: `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`
- every text twice as long, to see what doesn't fit: `-NSDoubleLocalizedStrings YES`
