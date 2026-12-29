# Agent client icon sources

These images identify third-party coding agents in Browsa's setup and activity UI. All trademarks and logos remain the property of their respective owners. Browsa normalized the images to a shared 256 × 256-pixel macOS-style rounded-square canvas, preserving each brand's mark and colors while making the outer geometry and transparent padding consistent. The user-supplied VS Code and Grok Build tiles were cropped from their 206 × 206-pixel main artwork, scaled to that canvas, and given the same alpha mask as the other clients. The `agent-cursor.png` filename is retained for Cursor/Grok Build compatibility. The bright outer highlight rim present in the Mistral Vibe and Grok Build source artwork was flattened into the surrounding tile color in `agent-mistral-vibe.png` and `agent-cursor.png`; the alpha geometry and brand marks are unchanged.

| Bundled file | Client | Source |
| --- | --- | --- |
| `agent-claude-code.png` | Claude Code | Official Claude for macOS app icon, from `/Applications/Claude.app/Contents/Resources/electron.icns`; https://claude.ai/ |
| `agent-codex.png` | Codex | LobeHub Lobe Icons, `packages/static-png/light/codex-color.png`; https://github.com/lobehub/lobe-icons and https://lobehub.com/icons/codex. See `LICENSE-LobeIcons.txt` (MIT). |
| `agent-cursor.png` | Grok Build (formerly Cursor) | User-supplied Grok Build icon, normalized to the shared canvas. |
| `agent-vs-code.png` | VS Code | User-supplied VS Code icon, normalized to the shared canvas. |
| `agent-mistral-vibe.png` | Mistral Vibe | Official Vibe for macOS app icon, from `/Applications/Vibe.app/Contents/Resources/icon.icns`; https://docs.mistral.ai/vibe/code/overview |
| `agent-open-code.png` | OpenCode | Official OpenCode favicon; https://opencode.ai/favicon.svg |
| `ai-siri.png` | Apple Intelligence, in Chat’s model menu and settings | User-supplied Siri app icon, cropped to the shared canvas. A trademark of Apple Inc. |
| `ai-omlx.png` | oMLX, in Chat’s model menu and settings | User-supplied oMLX app icon. A trademark of its owner. |
