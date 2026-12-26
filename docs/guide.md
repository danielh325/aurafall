# Using Aurafall

Everything it can do, how to set up your phone, and what to know about safety. For the short version, see the [README](../README.md).

**Contents:** [What it can do](#what-it-can-do) · [Use it](#use-it) · [From your phone](#from-your-phone) · [Safety and privacy](#safety-and-privacy) · [Optional extras](#optional-extras) · [Development](#development)

## What it can do

- **Controls your Mac:** apps, windows, menus, the Dock and browser tabs.
- **Talks back:** reads a short summary of what it did aloud in a natural voice that runs on your Mac. The voice downloads once, on first launch (about 150 MB).
- **Runs simple commands instantly:** "can you go to Safari", "scroll down", "a little more", "press command T", "type hello" or "search Google for flights" skip the AI entirely, and so do chains of them, like "open Cursor and Terminal, then go to localhost 3000".
- **Starts before the plan is finished:** the first app you name opens at once, and steps run while Claude is still writing the rest. In a terminal it carries on the moment a command is done.
- **Answers as soon as it's done:** Claude writes its reply along with the steps, so you hear it when they finish. It still checks the screen afterwards and corrects itself if something is off.
- **Repeats without Claude:** ask for the same fixed thing again, like "put Cursor on the left and Chrome on the right", and it runs at once. If a step no longer works, Claude takes over. Commands that commit, push or delete are never repeated this way. Reset it in **Settings › General › Memory**.
- **Leaves password apps alone:** 1Password, Bitwarden, Apple Passwords and similar are hidden from its screenshots.
- **Runs agents side by side:** up to four Claude Code or Codex jobs in the background.
- **Works your other AIs:** asks ChatGPT or Claude in their own apps, answers Claude Code in your terminal, and passes answers between them.
- **Listens:** talk instead of typing. Your speech is turned into text on your Mac, in about a tenth of a second.
- **Works from your phone:** hold a button, say what you want, and hear the answer there. On Android, the button on your headphones does it too, with the phone locked in your pocket. Off until you [set it up](#from-your-phone).
- **Shows you where:** ask "where do I click to rename this?" and it draws around the place, with an arrow and a short note beside it. The drawing follows the page as it scrolls, and everything goes away by itself once you have had time to read it.

## Use it

| To do this | Do this |
|---|---|
| Show or hide the bar | <kbd>⌃</kbd> <kbd>Space</kbd> |
| Talk | <kbd>⌘</kbd> <kbd>D</kbd> with the bar focused, or click the mic |
| Talk without touching it | Say "Hi Jarvis" to bring it up and "bye" to put it away. Off at first; switch it on and pick a name in **Settings › General › Wake by name** |
| Leave it running while you're out | Right-click the Dock icon and pick **Leave it running**, then close the lid. Limits, and a test for your own MacBook, are in **Settings › Away**. To have Aurafall back after a restart, switch on **Start Aurafall at login** in General |
| Hear shorter or fuller answers | Say "too long" or "next time just say done" after a reply, or pick what you'd like to hear in 30 examples in **Settings › Teach** |
| Stop everything | Say or type "stop", or press <kbd>Esc</kbd> <kbd>Esc</kbd> |
| Approve a pending action now | <kbd>Tab</kbd> |
| Keep a note on the screen longer | Rest the mouse on it |
| Read the last reply again | Click the small speech bubble under the bar |
| Take over | Move the mouse or type; Aurafall waits for you |

Things to try:

- `Open Calculator, work out 48 × 17 and put the answer in a new note`
- `Have Claude fix the tests in ~/code/app, and ask Codex to review ~/code/site`
- `Ask ChatGPT what this error means`
- `Tell Claude Code to run the tests again`
- `Where do I click to export this?`
- `Show me how to make a new repository here`
- `Ask Sentient to plan my week` (experimental, needs the Sentient OS app)

Change the shortcut, model, speed and colours in **Settings** (<kbd>⌘</kbd> <kbd>,</kbd>). The default model is Sonnet; Opus is one click away.

## From your phone

Your phone and your Mac find each other through [Tailscale](https://tailscale.com), a private network of your own devices that is free for personal use. Nothing is opened to the internet.

1. Install Tailscale on your Mac and your phone, and sign in to the same account on both.
2. In Aurafall, open **Settings › Phone** and switch on **Use Aurafall from my phone**. If a **Turn on HTTPS** button appears, click it: phones only allow the microphone on a secure page. The certificate lists your Mac's Tailscale name publicly.
3. Click **Show a code** and point your phone's camera at it. On an iPhone, add the page to your Home Screen first and pair it from there. On Android, the page works as it is, or tap **Open in the app** if you have installed [the Android app](../Android/Jarvis/README.md), which also works with the screen off.

Hold the button to talk, or tap to start and tap to send. You can also type, stop the Mac, look at its screen, and answer its questions. If the network drops, the phone sends your request again, and your Mac still does it only once. Your Mac has to be awake and unlocked; **Leave it running** sees to that while you're out.

**Chinese:** phone apps that offer it can also be used in Mandarin. Switch on **Understand Chinese** in **Settings › Phone** once. Your Mac then turns Chinese speech into text itself, with Apple's speech model, and answers in Simplified Chinese.

**A copy of your own:** `AURAFALL_APP_NAME="Jarvis" AURAFALL_BUNDLE_ID="local.jarvis.app" ./scripts/bundle.sh` builds one under another name. Don't run both at once: they share the shortcut, Esc Esc and the phone connection.

## Safety and privacy

- **A paired phone can do everything Aurafall can,** and that is nearly everything on your Mac. Only pair your own phones, and click **Remove** in Settings › Phone if you lose one. Codes work once, for five minutes. When a phone's request needs your OK, Aurafall waits for a clear yes and never goes ahead by itself. With the Android app, whoever holds your locked phone can talk to your Mac with the headphones' button; **Only my voice** keeps most people out.
- **Screenshots go to Claude.** Most requests include one, so close anything private first.
- **It pauses before acting on your behalf.** Aurafall is told to check before it sends, buys or permanently deletes anything, and always checks before a coding agent starts. The countdown **continues on its own** after 4 seconds unless you cancel. You can make it longer in Settings.
- **Waking it by name keeps the microphone on,** so macOS shows its orange dot. What it hears is turned into text on your Mac and forgotten unless it starts with a greeting and the name. With **Only my voice** on, what others say isn't even turned into text. Once awake it follows voices about as near as yours, but someone close by can still set it off. A locked Mac ignores the name.
- **Away mode leaves your Mac unlocked with the lid closed,** behind a black screen, because Aurafall can't use a locked Mac. It locks when someone opens the lid or touches it, and no password is stored. Until then it ignores voices in the room and says nothing aloud, and anything that needs your OK waits for a yes from your phone. Don't put your Mac in a bag while it's on: it keeps running.
- **Only my voice** ignores other people in the room and leaves out what they say while you talk; "stop" still works for everyone. Off at first; switch it on in **Settings › My voice** and read four sentences aloud, which takes about 20 seconds. You can whisper or mumble afterwards. If it isn't sure it was you, it does nothing and says so. It can't separate people who talk at the same moment, and it isn't a lock: someone who sounds like you, a recording or an AI copy of your voice can get through. Your Mac keeps numbers that describe your voice, never a recording.
- **It can make mistakes.** Keep an eye on it, especially with anything important.
- Memory and settings stay on your Mac. Usage counts toward your Claude plan, and toward your ChatGPT plan if you use Codex.

## Optional extras

- **Codex jobs** need the [Codex CLI](https://github.com/openai/codex), signed in.
- **Spoken replies** use [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) through [FluidAudio](https://github.com/FluidInference/FluidAudio) (both Apache-2.0). Change the voice or turn it off in Settings › General.
- **Voice** shows your words live with Apple's speech recognition, then gets the final text from [Cohere Transcribe 2.0 Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml) (English, Apache-2.0) on the Neural Engine, also through FluidAudio. That one copes better with mumbling, whispering and single words; where the two differ, Claude gets both. It downloads once, the first time you use the mic (about 450 MB); until then Apple's text is used. Your words go to Claude as soon as you pause, so it can answer sooner. If you start with an app ("open Terminal and…"), it opens while you are still talking; everything else waits until you have finished.
- **Only my voice** and noticing when you have finished talking use two small models that come with the app: ReDimNet2+ (Apache-2.0) and Silero VAD (MIT). [More about them](../Assets/README.md).

## Development

```bash
swift test                                   # unit tests
AURAFALL_E2E=1 swift test --filter e2e       # uses real Claude and Codex accounts
AURAFALL_E2E=1 swift test --filter e2eVibeCoding   # 15 developer chains: real Claude, pretend Mac, with timings
bunx playwright@1.65.2 install --only-shell chromium   # once, for the next one; needs Bun (https://bun.sh)
AURAFALL_E2E=1 swift test --filter e2ePhoneApp     # the phone app in a headless browser with a fed microphone, no Claude
AURAFALL_E2E=1 swift test --filter e2eAndroidApp   # the Android app's network code with the Mac's real server, no Claude
```
