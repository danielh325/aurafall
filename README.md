<div align="center">

# Aurafall

**A small glass bar for macOS that sees your screen and does things for you**

[Eunchan Hwang](https://eunchan.dev)

<a href="docs/guide.md"><img alt="Guide: Everything it does" src="https://img.shields.io/badge/Guide-Everything%20it%20does-555555?style=flat-square"></a>
<a href="docs/guide.md#safety-and-privacy"><img alt="Guide: Safety and privacy" src="https://img.shields.io/badge/Guide-Safety%20and%20privacy-555555?style=flat-square"></a>
<a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-6A1B9A?style=flat-square"></a>

<img src="Assets/design.svg" alt="The Aurafall bar when ready, listening, working, and opened while it listens" width="100%">

<sub>Illustration of the interface</sub>

</div>

**In short:** ask for something in plain language, and Aurafall clicks, types and scrolls to get it done. Free and open source. It runs on [Claude Code](https://claude.com/claude-code), with your Claude plan or with GPT, Gemini, DeepSeek, Kimi or another AI.

**Built with** Swift · SwiftUI · Claude Code · FluidAudio (Kokoro, Cohere Transcribe) · Kotlin (Android app)

[iOS companion](iOS/README.md) · [Android companion](Android/Jarvis/README.md) · [Mobile release checks](docs/mobile-release.md) · [Performance tests](docs/skydive-comparison.md) · [Local benchmark](docs/localbench.md) · [OSWorld setup](docs/osworld.md)

## Install

You need a Mac with Apple silicon, macOS 26 and [Xcode 26](https://apps.apple.com/app/xcode/id497799835).

```bash
git clone https://github.com/danielh325/aurafall.git && cd aurafall && ./scripts/install.sh
```

It checks what is missing, builds the app and opens it. Then:

1. Click **Grant** next to Accessibility and Screen Recording. A small bar under System Settings [shows the steps](docs/guide.md#permissions).
2. [Choose your AI](#choose-your-ai). If Claude Code is missing, click **Install** there.
3. Press <kbd>⌃</kbd> <kbd>Space</kbd> and ask, or press <kbd>⌘</kbd> <kbd>D</kbd> to talk.

**Can't hear you from across the room?** Turn **System Settings › Sound › Input › Input volume** all the way up. On a MacBook Air, that took "Hi Jarvis" from about 3 meters to roughly 8–10. [More about this](docs/guide.md#hearing-you-from-further-away)

Things to try:

- `Open Calculator, work out 48 × 17 and put the answer in a new note`
- `Have Claude fix the tests in ~/code/app, and ask Codex to review ~/code/site`
- `Where do I click to export this?`

Move the mouse or type to take over. Say "stop" or press <kbd>Esc</kbd> <kbd>Esc</kbd> to stop everything.

## What it does

- **Controls your Mac:** apps, windows, menus, the Dock and browser tabs.
- **Listens and talks back,** with speech handled on your Mac.
- **Listens only to you,** if you like, and ignores other people's voices. Choose **Only me** in **Settings › My voice**.
- **Unlocks your Mac by voice:** say "Hey Jarvis, unlock my Mac" at the Mac or into your phone. It's new, and off until you [set it up](docs/guide.md#unlocking-by-voice).
- **Works from your phone,** in English or Chinese, with an [iPhone](iOS/README.md) and an [Android](Android/Jarvis/README.md) app.
- **Runs coding agents side by side:** up to four Claude Code or Codex jobs.
- **Shows you where to click,** with an arrow on your screen.
- **Skips the AI for simple commands,** so "scroll down", "click Save" or "open Cursor and Terminal" is instant.
- **Hides password apps** such as 1Password and Bitwarden from its screenshots.

## Choose your AI

You are asked after the setup, and can change it in **Settings › General › AI**. Anything but Claude needs its own API key, or a model running on your Mac.

| AI | What you need |
|---|---|
| Claude | A Claude plan |
| DeepSeek | A [DeepSeek key](https://platform.deepseek.com/api_keys) |
| Kimi | A [Kimi key](https://platform.kimi.ai) |
| GPT, Gemini, Grok, GLM, Qwen, MiniMax, Mistral | An [OpenRouter key](https://openrouter.ai/settings/keys). One key works for all of them |
| Other, such as a local model in Ollama | An address that works like Anthropic's, and a model that can see pictures |

All of them run on [Claude Code](https://claude.com/claude-code), a free program Aurafall can install for you. Only Claude itself needs a Claude account.

DeepSeek, Kimi and the rest are new and less tested than Claude. [More about other AIs](docs/guide.md#other-ais)

## Before you rely on it

- **Screenshots go to the AI you pick.** Close anything private first.
- **It can make mistakes.** It asks before it spends money or permanently deletes anything. Before it sends a message there is only a countdown, which **continues on its own** after 10 seconds unless you say no. You can make each of them stricter or looser in Settings › Confirmations.
- **It gets full control of your Mac,** and so does a phone you pair with it. Only pair your own.
- **A copy of your voice might unlock your Mac,** such as a good recording. If that worries you, leave voice unlocking off.

Read the full [safety and privacy notes](docs/guide.md#safety-and-privacy) before you leave it running.

## License

[MIT](LICENSE). Independent project inspired by OpenAI's Skydive. Not affiliated with OpenAI, Anthropic or Sentient OS.

---

<div align="center">

Want to help? Start with the [project structure and tests](docs/guide.md#development). Questions or bugs? [Open an issue](https://github.com/danielh325/aurafall/issues). If this helped you, a star helps others find it.

**[Eunchan Hwang](https://eunchan.dev)** · BME + CS at Duke<br>
[GitHub](https://github.com/danielh325) · [LinkedIn](https://www.linkedin.com/in/eunchan-hwang) · [Google Scholar](https://scholar.google.com/citations?user=YrZVmdQAAAAJ) · [Email](mailto:eunchan.hwang@duke.edu)

</div>
