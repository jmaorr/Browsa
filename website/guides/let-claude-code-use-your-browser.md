---
title: Let Claude Code, Codex or Cursor use your everyday browser
description: Connect a coding agent to the browser you're signed in to. How to set up Browsa's local MCP server, what an agent can and can't do, and how to point at a component.
answer: Browsa runs a local MCP server, so Claude Code, Codex, Cursor or VS Code can open pages, read them and test your work in the browser you're already signed in to. You connect it with one button, agents work in a Space of their own, and you can stop them at any time.
date: 2026-12-22
order: 5
poster: /media/browsa-mac.webp
---
Coding agents can already drive a browser. It's usually a separate one, though, without your logins or your password manager. So you end up working in one browser and testing in another. Browsa brings the agent to the browser you use every day.

## Connect your agent

1. Open the Library in Browsa and turn on the **Agent Pack**.
2. Go to Settings › Agents and press **Add** next to Claude Code, Codex, Cursor or VS Code.
3. Start a session with your agent. Its row shows Connected when it reaches Browsa.

If you'd rather do it by hand, this is the command for Claude Code. Copy your token from Settings › Agents.

```
claude mcp add --scope user --transport http browsa \
  http://127.0.0.1:47913/mcp \
  --header "Authorization: Bearer <your token>"
```

The [developer page](/mac/developers/#connect) has the settings for the others.

Then ask for something, such as "open localhost:3000 and check the sign-in form".

## What an agent can do

| Tools | What they're for |
|---|---|
| `tab_open`, `tabs_list`, `page_navigate` | Opening pages and finding its way around |
| `page_read`, `page_screenshot` | Reading a page, or seeing it |
| `page_click`, `page_type` | Using a page |
| `page_eval` | Running JavaScript, on localhost only |
| `notes_list`, `notes_add`, `notes_reply`, `notes_resolve` | Working through your notes |

## How you stay in control

- **It has its own Space.** Agents open pages in an Agent Space, and your window only goes there if you choose to watch.
- **Your tabs ask first.** Using one of your own tabs, or listing them, needs your permission.
- **You can see every step.** Each call shows in the Agents panel as a plain sentence.
- **Stop is always there.** It sits at the top of the sidebar while an agent is working, and refuses everything that changes a page until you resume.
- **It's local.** The server only answers programs on your Mac that hold its token.

Browsa doesn't send anything to an AI service itself. But whatever an agent reads goes wherever that agent sends it, under its own terms, so treat it the way you'd treat a colleague at your keyboard. Be careful with accounts that can spend money or delete things.

## Point at a component, not just a div

Describing a problem on a page is slow. With Notes, you pick the thing itself and leave a comment on it. Press ⇧⌘M to start.

Your agent gets the note along with ways to find that element in your code. In React, Vue, Svelte and Angular projects, that includes the component and the ones around it. On many development builds it includes the file and line too. It makes the change, replies to the note and marks it resolved.

React 19 no longer gives the file and line by itself, so for those projects you'll need a build plugin that adds them, such as react-dev-inspector.

## Find your dev servers

Radar is part of the same pack. It lists the dev servers running on your Mac by project and branch, worktrees included, and reloads a tab when its server comes back.

## Questions

### Can the agent see my passwords?

No tool gives an agent your saved passwords or cookies. It works through pages, though, so it can see whatever is on a page it opens while you're signed in.

### Does this work with any MCP client?

Yes, if it can connect to an MCP server over HTTP with a token. Settings › Agents has a setup you can copy.

### Does it cost anything?

Browsa is free and open source. You pay for your agent as you normally would.
