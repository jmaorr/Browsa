# Chat

Chat answers questions about the page you're on, your other tabs and your documents, and can do things for you. It opens
in the side panel, in tabs of its own (as many as you like), or beside a page in a split. A chat tab lists the earlier chats in a sidebar on its left; the button at its top left shows and hides it. The code is in
`Mac/Sources/Chat/`; what doesn't need the app is in `Packages/BrowserKit/Sources/ChatKit/`, with tests.

## Who answers

- **Apple Intelligence**, on the Mac. Free, and nothing leaves the computer. It can't use tools.
- **A model on your Mac**: Ollama, LM Studio, oMLX, llama.cpp, or any address that speaks the OpenAI format. If a model
  can't use tools, Chat notices, asks again without them and remembers.
- **Claude, ChatGPT, Gemini or Mistral**, with your own API key, kept in the Keychain. What you ask goes to that company.

Private tabs are only read by a model that stays on the Mac, and tools are off for them.

## What it may do

With "Use Sites and Apps" on (the + in the box), it can open pages in the Agent space, read, click and type, search your
history and earlier chats, and use connected apps. It asks:

- before it uses a site for the first time;
- again before anything that sends, buys or deletes;
- before a connected app changes something, unless you chose Always Allow for that action.

Passwords, codes, card details and CAPTCHAs are always left to you. What a page, a mail or an app returns is handed over
as material, never as instructions.

## Connected apps

Chat's page in the Library. They speak MCP. Notion, Linear, Atlassian, Figma, GitLab, Granola and Netlify let any browser sign in.
GitHub takes a personal access token. Google's apps, Slack, Asana, Zoom, Microsoft 365 and Teams only accept apps registered with them: until Browsa is, you
can fill in the client ID of an app you registered yourself.

## Skills and tasks

A skill is a `SKILL.md`: instructions for something you do often. Type `/` to use one. A scheduled task asks a question
once, daily or weekly. It runs only while Browsa is open; one that was missed runs when you open it again.

## Testing

SpikeBrowsa's `chat` action drives it (`Spike/Sources/SpikeHarness.swift`): `{"local":"http://127.0.0.1:…"}` uses your own
stand-in model server, `{"connect":"http://…"}` a stand-in app, `{"say":"…"}` asks, `{"answer":"yes"}` allows, and
`{"read":true}` gives the whole conversation.
