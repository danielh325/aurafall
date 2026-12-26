<div align="center">

# Aurafall

**A small glass bar for macOS that sees your screen and does things for you**

[Eunchan Hwang](https://eunchan.dev)

<a href="docs/guide.md"><img alt="Guide: Everything it does" src="https://img.shields.io/badge/Guide-Everything%20it%20does-555555?style=flat-square"></a>
<a href="docs/guide.md#safety-and-privacy"><img alt="Guide: Safety and privacy" src="https://img.shields.io/badge/Guide-Safety%20and%20privacy-555555?style=flat-square"></a>
<a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-6A1B9A?style=flat-square"></a>

<img src="Assets/design.svg" alt="The Aurafall bar when ready, working, and checking with you" width="100%">

<sub>Illustration of the interface</sub>

</div>

**In short:** ask for something in plain language, and Aurafall clicks, types and scrolls to get it done. It runs on your own Claude Code login, so you do not need an API key.

**Built with** Swift · SwiftUI · Claude Code · FluidAudio (Kokoro, Cohere Transcribe) · Kotlin (Android app)

## Highlights

- **Controls your Mac:** apps, windows, menus, the Dock and browser tabs.
- **Fast:** simple commands like "scroll down" or "open Cursor and Terminal" skip the AI, and fixed requests you repeat run without it.
- **Listens and talks back:** speech is turned into text on your Mac, and it tells you aloud what it did.
- **Works from your phone:** hold a button, say what you want, and hear the answer there.
- **Runs agents side by side:** up to four Claude Code or Codex jobs in the background.
- **Shows you where:** ask "where do I click to rename this?" and it draws an arrow on your screen.
- **Leaves password apps alone:** 1Password, Bitwarden, Apple Passwords and similar are hidden from its screenshots.

## How it works

1. **You ask,** by typing, talking or from your phone.
2. **It looks:** most requests send Claude a screenshot of your screen.
3. **It acts:** Claude plans the steps, and Aurafall starts them while the rest is still being written.
4. **It checks:** it looks at the screen again and corrects itself if something is off.

Move the mouse or type at any time to take over. Say "stop" or press <kbd>Esc</kbd> <kbd>Esc</kbd> to stop everything.

## Getting started

You need macOS 26, Xcode 26 or newer, and [Claude Code](https://claude.com/claude-code), signed in.

```bash
git clone https://github.com/danielh325/aurafall.git
cd aurafall
./scripts/bundle.sh
open build/Aurafall.app
```

On first launch, click **Grant** next to Accessibility and Screen Recording. A small bar under System Settings shows the steps.

- **macOS 27.3 or newer:** Accessibility is now called *System & App Protection Override*. Click **+**, choose Aurafall, pick **Override System Protections**, review and OK each item, then **Allow**. This gives Aurafall full control of your Mac, so only do it if you trust it. *Choose Apps* limits it to the apps you pick.
- **Earlier versions, and Screen Recording:** switch Aurafall on in the list. Microphone access is only needed for voice.

> Rebuilding resets these permissions. To keep them, build with your own signing certificate: `AURAFALL_SIGN_ID="Your Certificate" ./scripts/bundle.sh`

Press <kbd>⌃</kbd> <kbd>Space</kbd> to show the bar and <kbd>⌘</kbd> <kbd>D</kbd> to talk. Things to try:

- `Open Calculator, work out 48 × 17 and put the answer in a new note`
- `Have Claude fix the tests in ~/code/app, and ask Codex to review ~/code/site`
- `Where do I click to export this?`

The [guide](docs/guide.md) covers every shortcut, [setting up your phone](docs/guide.md#from-your-phone) and [running the tests](docs/guide.md#development).

## Project structure

```
Sources/Aurafall/     the app: bar, screen reading, control, agents and voice
Tests/AurafallTests/  unit and end-to-end tests
Phone/                the web app for phones: plain HTML, CSS and JavaScript
Android/Jarvis/       the Android app, in Chinese and English: Kotlin and Compose
Android/archive/      the earlier Aurafall for Android, kept for reference
scripts/bundle.sh     builds and signs Aurafall.app
docs/                 the guide, and how the phone link works
Assets/               logo and illustration
```

## Limitations

- **Screenshots go to Claude.** Close anything private first.
- **It can make mistakes.** It is told to check before it sends, buys or permanently deletes anything, but the countdown **continues on its own** after 4 seconds unless you cancel. You can make it longer in Settings.
- **A paired phone can do nearly everything on your Mac.** Only pair your own phones.
- It needs macOS 26 or newer and uses your Claude plan.

Read the full [safety and privacy notes](docs/guide.md#safety-and-privacy) before you leave it running.

## License

[MIT](LICENSE). Independent project inspired by OpenAI's Skydive. Not affiliated with OpenAI, Anthropic or Sentient OS.

---

<div align="center">

Questions or bugs? [Open an issue](https://github.com/danielh325/aurafall/issues). If this helped you, a star helps others find it.

**[Eunchan Hwang](https://eunchan.dev)** · BME + CS at Duke<br>
[GitHub](https://github.com/danielh325) · [LinkedIn](https://www.linkedin.com/in/eunchan-hwang) · [Google Scholar](https://scholar.google.com/citations?user=YrZVmdQAAAAJ) · [Email](mailto:eunchan.hwang@duke.edu)

</div>
