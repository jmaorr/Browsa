# Extending Browsa (Mac)

Three ways in, all free, all running inside WebKit:

1. **Extensions people already use.** Safari extensions from apps on the Mac (1Password,
   Bitwarden, Proton Pass…), plus Chrome Web Store and Firefox Add-ons links pasted in Settings >
   Extensions. Browsa downloads, unpacks and updates store extensions itself, once a day, and asks
   again when an update wants more permissions, or when an extension wants one it only said it might need
   (see "Permissions an extension may ask for later" in `docs/web-extensions.md`).
2. **Browsa plugins.** A normal web extension with a `browsa` block in its manifest, which can add a
   sidebar section, a right-panel page, commands, badges and agent tools. Each part is a
   permission people see before adding it.
3. **Agents.** A local MCP server so coding agents can use the browser, plus Margin notes they can
   read and resolve.

## Code map

| Piece | Where |
| --- | --- |
| Store links, update checks, CRX unpacking | `Packages/BrowserKit/Sources/Extensibility/ExtensionSources.swift` |
| Installed list, installer, updater | `.../Extensibility/ExtensionCatalog.swift`, `Mac/Sources/State/Library+Extensions.swift` |
| Manifest and the `browsa` block | `.../Extensibility/ExtensionManifest.swift` |
| Margin notes | `.../Extensibility/Margin.swift`, `Mac/Sources/Views/RightPanel.swift` |
| MCP toolbox (transport-free) | `.../Extensibility/AgentToolbox.swift` |
| Localhost endpoint, Agent space, asking | `Mac/Sources/Agents/` |
| Right-hand panel | `Mac/Sources/Views/RightPanel.swift` (⌥⌘S) |

## The `browsa` manifest block

```json
{
  "manifest_version": 3,
  "name": "Localhost Radar",
  "version": "1.0",
  "background": { "service_worker": "background.js" },
  "side_panel": { "default_path": "panel.html" },
  "browsa": {
    "sidebar": { "page": "sidebar.html", "title": "Dev servers" },
    "panel": { "page": "panel.html", "title": "Radar", "icon": "dot.radiowaves.left.and.right" },
    "commands": [{ "id": "open-all", "title": "Open every dev server" }],
    "agentTools": [{ "name": "radar_list", "description": "Dev servers running on this Mac" }],
    "badges": true
  }
}
```

Plugins talk to Browsa with native messaging to the host `app.browsa`
(`badge.set`, `commands.register`, `ui.toast`, `tabs.open`, `agentTool.result`, `notes.list`).
Everything else is the standard WebExtensions API, so a plugin also works as a plain extension
elsewhere.

## Agents

Turn on Library > Agents, then press Add next to Claude Code, Codex, Cursor or VS Code. Claude
Code is added with its own `claude mcp add --scope user`; the others get Browsa's entry written
into their settings file (`~/.codex/config.toml`, `~/.cursor/mcp.json`, VS Code's user `mcp.json`),
leaving everything else in it as it was. Each row says whether the agent has Browsa, whether its
token is current, and ticks Connected when the agent starts a session. Reset Token updates every
agent Browsa set up.

By hand, for Claude Code:

```sh
claude mcp add --scope user --transport http browsa http://127.0.0.1:47913/mcp --header "Authorization: Bearer <token from Settings>"
```

Without `--scope user`, Claude Code only has Browsa in the folder it was added from. Setup for the
other agents, and what to check when one won't connect, is at
[browsa.app/mac/developers/#connect](https://browsa.app/mac/developers/#connect).

Tools: `tabs_list`, `tab_open`, `tab_close`, `page_navigate`, `page_read`, `page_do`, `page_click`,
`page_type`, `page_screenshot`, `page_handoff`, `page_eval` (localhost only), `notes_list`, `notes_add`,
`notes_reply`, `notes_resolve`. Agents open pages in an **Agent** space, and can close only tabs there.
Nothing in the Agent space asks first, on any site, signed in as you; using one of your own tabs, or listing them,
asks once until Browsa quits (`AgentAccess.swift`). A yes follows the agent wherever it takes that tab. If you take
the tab to another site yourself, it asks again before the agent sees anything there. The page script checks the
site itself, since a tab's address changes before its page does. After a no, the same thing isn't asked again for
a minute. Every call shows in the Agents panel, and Stop
refuses everything that changes a page until resumed. The endpoint listens on 127.0.0.1 only, needs the
bearer token, and refuses requests that carry a web page's Origin.

**Working in few, small calls.** The page tools are built so an agent spends little time and text:

- `tab_open` and `page_navigate` answer with the page itself, so there's no separate read.
- `page_read` gives a short outline, not the page's code: text, with a number on everything you can use
  (`[13 button:Add]`). A number works until its element is gone, and is never used again for another one.
  `find`, `selector` and `scope` narrow it down.
- `page_do` runs up to 40 steps (click, type, press, scroll, hover, wait) in one call and stops at the
  first that fails.
- An action answers with what changed on the page, so there's no need to read it again.

While an agent works in a tab, its clicks can't start a call or an email, open another app, choose a file, put a
window on your screen or move you to another tab. The agent is told what was held back, and what a page's dialog
said when nobody was there to answer it.

Passwords (shown ones too), card numbers and one-time codes are masked in what an agent reads, though not in a
screenshot, where a shown one is as readable as it is to you. Frames from another site can't be read; a
screenshot shows them.

**On the page.** While an agent works in a tab, light flows in over the page's edges and the agent has a
cursor of its own, in its own colour, that says what it's doing. The bar at the bottom has Take Over, which
keeps the agent off that tab until you press Give Back, and Stop. With `page_handoff` the agent asks you to
do a step itself, such as signing in, and carries on when you press Done. The drawing is in
`Mac/Sources/Agents/AgentPresence.swift` and `AgentGlow.metal`, the page script in `AgentPageScript.swift`.

**Where a note points.** A note on an element stores several ways to find it, and `notes_list` gives
an agent all of them, to use in this order:

1. `component.source`, a file and line (`src/LoginForm.tsx:42:7`). Known on development builds only:
   from React 18 and earlier, Svelte, or attributes a build plugin leaves on elements (`data-source`,
   react-dev-inspector, Vue's and Astro's inspectors, Sentry). Vue gives the file without a line.
   React 19 gives no source unless such a plugin is in use.
2. Things to search the code for: `component.name` and `component.chain` (the components around the
   element, nearest first; React, Vue, Svelte, Angular), then `hooks` (test id, id, role, accessible
   name, text, tag, classes).
3. `selectors`, CSS selectors for the live page, most reliable first: a test id, a lasting id, an
   accessible name, then a short path of tags. `selector` is the first of them.

The component details are read by one fixed, read-only script in the page's own world when the note is
made (`NoteProbe` in `Mac/Sources/Views/NotesPanel.swift`), since frameworks keep them where Browsa's
own script world can't see. A page can put anything there, so they are checked and cut to size in
`MarginAnchor.swift` and used only for display and as hints for agents. The same stored tag and text
let the pins on the page tell when a selector has started matching a different element.

## WebKit limits to design around

- **Extension frames.** When a page loads an extension's frame or file (an inline menu, an injected
  iframe), WebKit stops that extension's background a few seconds later. This only happens in
  third-party browsers, not Safari, and has been reported to Apple. Extensions that only use content
  scripts work; password-manager inline menus don't yet.
- **No API wrapping.** Wrapping `chrome.*` in a JS Proxy stops runtime messages reaching the
  background, so Chrome APIs WebKit lacks have to be filled natively, not from script.

## Password managers

Native messaging from an extension to a desktop app (how 1Password's Chrome extension talks to the
1Password app) needs that app's cooperation, so Chrome versions of password managers don't unlock
yet. The Safari versions, which ship inside the apps, do. Settings > Extensions points people there.
