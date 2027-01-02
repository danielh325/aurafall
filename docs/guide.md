# Using Aurafall

Everything it can do, how to set up your phone, and what to know about safety. For the short version, see the [README](../README.md).

**Contents:** [Permissions](#permissions) · [What it can do](#what-it-can-do) · [Use it](#use-it) · [Other AIs](#other-ais) · [From your phone](#from-your-phone) · [Scheduled tasks](#scheduled-tasks) · [Chat alerts](#chat-alerts) · [Safety and privacy](#safety-and-privacy) · [Optional extras](#optional-extras) · [Development](#development)

## Permissions

On first launch, click **Grant** next to Accessibility and Screen Recording. A small bar under System Settings shows the steps.

- **macOS 27.3 or newer:** Accessibility is now called *System & App Protection Override*. Click **+**, choose Aurafall, pick **Override System Protections**, review and OK each item, then **Allow**. This gives Aurafall full control of your Mac, so only do it if you trust it. *Choose Apps* limits it to the apps you pick.
- **Earlier versions, and Screen Recording:** switch Aurafall on in the list. Microphone access is only needed for voice.

To update, run `git pull && ./scripts/install.sh`. Every new build resets these permissions, unless you sign it with your own certificate: `AURAFALL_SIGN_ID="Your Certificate" ./scripts/install.sh`

## What it can do

- **Controls your Mac:** apps, windows, menus, the Dock and browser tabs.
- **Talks back:** reads a short summary of what it did aloud in a natural voice that runs on your Mac. The voice downloads once, on first launch (about 150 MB).
- **Runs simple commands instantly:** "can you go to Safari", "scroll down", "a little more", "press command T", "type hello", "save", "paste", "close this tab", "minimize", "full screen" or "search YouTube for jazz" skip the AI entirely, and so do chains of them, like "put Cursor on the left and Chrome on the right" or "open Cursor and Terminal, then go to localhost 3000".
- **Dictates into the focused text box.** Say “Type exactly the meeting is at three and we will bring coffee” or “Dictate see you at the station.” A single line goes straight to the box when Jarvis is free. Words like “and press Return” are part of the text. To ask for a draft or choose a destination, say something like “write a reply to Anna” instead.
- **Starts before the plan is finished:** the apps and well-known sites you start with ("open Chrome, go to YouTube and…") open while you are still talking. If you begin by looking something up ("check on Vercel whether…"), Claude gets the first words early and opens the right page meanwhile; anything beyond opening waits until you have finished. Steps run while Claude is still writing the rest. In a terminal it carries on the moment a command is done.
- **Answers as soon as it's done:** Claude writes its reply along with the steps, so you hear it when they finish. It still checks the screen afterwards and corrects itself if something is off.
- **Lets you know it's working:** if a request takes a while, it says something like "Okay, let me see" or "Just one moment" and answers once it is done. Quick ones just get their answer.
- **Presses what you name:** "click Save", "press the Downloads link" or "tap Dark mode". If exactly one thing in the front window has that name, your Mac presses it at once, without Claude. If there are two, if something covers it, or if it could send, pay, delete or allow something, Claude takes a look first, as before.
- **Presses buttons the moment they show up:** "press Download, and Save as soon as it comes up". Your Mac watches the window itself, so Claude needn't look again for each step. Anything that sends, pays, deletes or allows something still pauses for you first. Move the mouse or type to stop the wait.
- **Repeats without Claude:** ask for the same fixed thing again, like "start the dev server", and it runs at once. If a step no longer works, Claude takes over. Commands that commit, push or delete are never repeated this way. Reset it in **Settings › Memory**.
- **Checks what it types:** it waits until a text box has the cursor, looks whether the text is there and adds what is missing. Where an app doesn't show its text, it looks at the screen instead. If something goes wrong, the app and the reason go into the log of your Mac, never the text.
- **Leaves password apps alone:** 1Password, Bitwarden, Apple Passwords and similar are hidden from its screenshots.
- **Runs agents side by side:** up to four Claude Code or Codex jobs in the background. When one ends, you hear so in a sentence on the device that started it, as soon as nobody is talking. Its result is behind its name under the bar. Ask "What are my agents doing?", and it also tells you about your chats in Orca.
- **Works your other AIs:** asks ChatGPT or Claude in their own apps, answers Claude Code in your terminal, and passes answers between them.
- **Listens:** talk instead of typing. Your speech is turned into text on your Mac, in about a tenth of a second.
- **Works from your phone:** hold a button, say what you want, and hear the answer there. On Android, the button on your headphones does it too, with the phone locked in your pocket. Off until you [set it up](#from-your-phone).
- **Shows you where:** ask "where do I click to rename this?" and it draws around the place, with an arrow and a short note beside it. The drawing follows the page as it scrolls, and everything goes away by itself once you have had time to read it.

## Preview your settings

Open **Settings** and press **⌘F** to search for a feature such as “Face ID” or “quiet hours”. In **General**, click **Preview** to see the difference between mouse speed and the pause after each action. Your pointer stays where it is.

In **Appearance**, choose a reply style or edit the background and text separately. The sample uses fictional content. **Restore default colors** returns both to the original style. See [how the settings previews work](settings-comparison.md) for examples.

## Use it

| To do this | Do this |
|---|---|
| Show or hide the bar | <kbd>⌃</kbd> <kbd>Space</kbd>. While nothing is going on, the bar is only a small pill. Rest the mouse on it, click it or use the shortcut to open it. It grows with what you say or type. While it listens or works, it folds to the logo with what it is doing below; click the logo to open it again |
| Move the bar | Open it and drag it to the left, middle or right. In the middle, the pill sits in the menu bar beside the camera, so it covers no window |
| Talk | <kbd>⌘</kbd> <kbd>D</kbd> with the bar focused, or click the mic. While it listens, the bar is orange. A short sound tells you when it starts and stops, unless it says hi instead; **Settings › Speech** turns that off |
| Talk without touching it | Say "Hi Jarvis" to bring it up and "bye Jarvis" to put it away. It says hi and bye back, so you know it heard you. Off at first; switch it on and pick a name in **Settings › Speech**. It can also [hear you from further away](#hearing-you-from-further-away) |
| Keep the Mac awake | Say "keep my Mac awake for two hours", or pick a time in **Settings › Stay awake** and click **Start**. The time that is left counts down in the bar. The screen stays on, so it doesn't lock by itself either |
| Leave it running while you're out | Say "turn on away mode", then close the lid. That is **Stay awake** with both of its switches on: **Keep running when I close the lid** and **Black screen when I start**. The screen goes black at once, and you have 10 seconds to close the lid. A test for your own MacBook is in the same place. To have Aurafall back after a restart, switch on **Start Aurafall at login** in General |
| Hear shorter or fuller answers | Say "too long" or "next time just say done" after a reply, or pick what you'd like to hear in 30 examples in **Settings › Teach** |
| Teach it something for good | **Settings › Teach › Rules**: "When a task fails: say why in one sentence", or "When I ask about invoices: look in Numbers first", or "When I ask for my Instagram DMs: use the tab that's open". Or just say it, and it reads the rule back first. You can change, pause and delete each one. What you say in a request always comes first, and rules never change what it asks you before doing |
| See what it does without the AI | Ask for something twice with different words in it, such as "search YouTube for Messi" and "…for old dogs", and from then on it does "search YouTube for …" by itself. If a step no longer works, the AI goes on from there. **Settings › Memory › Routines** lists every routine with its steps. Search it, give one another phrase, have it relearned, or forget it. **Export…** writes them to a file to read |
| Hear when an AI chat finishes or needs input | Switch on **Settings › Notifications › Chat alerts** and the apps you want. [More](#chat-alerts) |
| Have something done later | Say "when my GPT usage has reset, send Continue in my ChatGPT chat" or "at eleven tonight, run the tests", or use **Settings › Tasks**. [More](#scheduled-tasks) |
| Change its settings by asking | "Talk a bit faster", "move your bar to the left" or "stop reading replies aloud". It asks once and changes nothing without your yes. "Stop asking me before sending messages" works too, for here or for your phone. What it asks before buying, deleting or anything else you can't undo stays in **Settings**, for you alone, like permissions and phones |
| See what takes long | Turn on **Settings › Usage › Timing log**. It counts your requests, shows how many needed no AI, how long they usually take, and for the latest ones where the time went. **Export…** saves all of them in a file |
| Move to another Mac, or keep a backup | **Settings › Backup** saves the settings you pick in a file, along with Teach answers and task shortcuts, and reads one back. You see every change first and can undo it |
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

## Hearing you from further away

A sleeping Mac can't hear "Hi Jarvis", so while it waits for its name your Mac stays awake with the screen off, on battery until it's as low as chosen under **Settings › Stay awake**. To use it with the lid closed, start **Stay awake** with **Keep running when I close the lid**, choose **Only me** in **Settings › My voice**, and connect AirPods or another microphone: closing the lid turns off the Mac's own.

If "Hi Jarvis" only works when you're close, turn up your microphone. Go to **System Settings › Sound › Input**, choose the microphone you use, and move **Input volume** to the maximum.

On one MacBook Air, that took it from about 3 meters to roughly 8–10, by one person's estimate. Your Mac and your room may differ.

- **Each microphone has its own level.** Some, such as many Bluetooth headsets, may not have a slider.
- **Other apps can change the level,** such as video call apps. If it stops hearing you from far away, check it again.
- **It also picks up other people and the TV more easily.** Choosing **Only me** in Settings › My voice helps.
- **If your voice sounds distorted when you sit close,** turn it down a little.
- **Noise, echo and walls** still limit the distance.

## Other AIs

Aurafall always runs on Claude Code, but Claude Code can send its requests to another company or to a model on your Mac. After the setup you are asked which AI you want; nothing is assumed. For another one than Claude you need no Claude account, only Claude Code itself, which Aurafall can install. You can change the AI in **Settings › General › AI**. Paste its key, which is kept in your Keychain. Background Claude Code jobs then use it too.

| AI | Address | Model | Can it see your screen? |
|---|---|---|---|
| DeepSeek | set for you | `deepseek-flash` | [Yes](https://api-docs.deepseek.com/guides/anthropic_api) |
| Kimi | set for you | `kimi-k3.1-pro` | Yes, according to its API reference |
| OpenRouter, for GPT, Gemini, Grok and more | set for you | pick one from the menu | Yes, according to its [API reference](https://openrouter.ai/docs/api/api-reference/anthropic-messages/create-a-message); not tried yet |
| Ollama, on your Mac | `http://localhost:11434` | one that can see pictures | [Pictures yes](https://docs.ollama.com/api/anthropic-compatibility); inside tool results isn't documented |
| GLM, Qwen or MiniMax with their own key | from their Claude Code instructions | one that can see pictures | Not documented for this kind of address |

- **It has to see pictures.** Aurafall works from screenshots, so a text-only model will click blindly.
- **Want a model that isn't in OpenRouter's menu?** Choose **Other**, enter `https://openrouter.ai/api` and the model's name from [its list](https://openrouter.ai/models).
- **Expect rougher results.** Aurafall is written for and tested with Claude. Anthropic [doesn't support](https://code.claude.com/docs/en/llm-gateway) using Claude Code with other models, so an update to it may break this.
- **Know where your screen goes.** With DeepSeek, Kimi, OpenRouter or another company, your screenshots and requests go to them, under their privacy policy and the laws of the country they are in. OpenRouter passes them on to the maker of the model you picked. With a model on your Mac, they stay on it.
- **Addresses must be `https`,** or `http` on this Mac. Your Claude sign-in is never sent to another service.
- **Coding jobs can read that service's key,** because Claude Code passes it on to the commands they run. Only start them in projects you trust.

## From your phone

There are two ways to connect them, and both can be on at once.

**Without any other app** ([Jarvis for iOS](../iOS/README.md), or [for Android](../Android/Jarvis/README.md) 2.2 or newer):

1. In Aurafall, open **Settings › Phone**, switch on **Use Aurafall from my phone** and then **Connect without Tailscale**.
2. Click **Show a code**, and in the app on your phone tap **Scan the code**.

The two find each other with [iroh](https://www.iroh.computer), and everything between them is encrypted. Where they can't reach each other directly, one of iroh's free relays passes it on. It can't read any of it, but sees addresses, times and amounts. These relays are meant for hobby use and come without a guarantee. The live screen is a video this way. Its two arrows scroll the Mac's active window, except while the Mac works on a request. **CC** at the top, a speech bubble on an iPhone, shows what Jarvis says as captions, also with the sound off. They fade once they can have been read; a tap keeps them and shows all of the text. How far a tap scrolls and how large the captions are is up to you, under **⋮ › Live screen** on Android and **More › Live Screen** on an iPhone. In the Android app's menu, **Stay connected** keeps the connection while you use other apps, so that alerts come at once; it needs a little more battery.

**Through [Tailscale](https://tailscale.com)**, a private network of your own devices that is free for personal use. This also works in the browser of any phone. Nothing is opened to the internet:

1. Install Tailscale on your Mac and your phone, and sign in to the same account on both.
2. In Aurafall, open **Settings › Phone** and switch on **Use Aurafall from my phone**. If a **Turn on HTTPS** button appears, click it: phones only allow the microphone on a secure page. The certificate lists your Mac's Tailscale name publicly.
3. Click **Show a code** and point your phone's camera at it. If **Connect without Tailscale** is on too, choose **Tailscale or browser** above the code first. On an iPhone, add the page to your Home Screen first and pair it from there, or scan the code in [Jarvis for iOS](../iOS/README.md). On Android, the page works as it is, or tap **Open in the app** if you have installed [the Android app](../Android/Jarvis/README.md), which also works with the screen off.

**"Hey Jarvis" on the phone** (Jarvis for iOS, or for Android 2.3 or newer): tap the sound wave at the top of the app and switch it on. "Hey Jarvis" begins a conversation, and "Bye Jarvis" ends it. You can talk over a reply: it stops, and what you said is your next request. On Android, a small bar over other apps does the same with a tap. The phone answers at once, also right next to your Mac, and the Mac then stays quiet. If an Android phone isn't sure it was called, it asks your Mac to listen to those two seconds again. If both hear what you ask for, it is done once.

Hold the button to talk, or tap to start and tap to send. You can also type, stop the Mac, look at its screen, and answer its questions. If the network drops, the phone sends your request again, and your Mac still does it only once. You may stop to think: what you say within five seconds counts as the rest of the request before it. If a request gets no answer because you already said the next one, the phone keeps it and offers to send it again. Your Mac has to be awake and unlocked. **Stay awake** sees to that while you're out, and your voice can [unlock it](#unlocking-by-voice).

**The Mac's settings on your phone:** under **⋮ › Mac settings** on Android, or under **More › Settings** on an iPhone, below the paired Mac’s name, you can see and change AI speeds, voices, alerts, quiet hours and Stay awake, and look at usage. Tasks, shortcuts, rules and saved routines can be added or changed there too, as on the Mac. If your Mac refuses something, it says why, and what you wrote stays. Your Mac checks every change by its own rules, and follows at once. Letting it listen for its name and anything about Stay awake take your fingerprint, face or PIN first, as they decide what a stranger could do. What it asks before doing, whose voice counts, unlocking, keys and permissions are only shown: those you change at the Mac. Nothing can be changed while the phone is locked.

**Language of the app:** English, Chinese or the same as this Mac, in **Settings › General › Language**. The phone apps have their own choice: under **⋮ › App language** on Android and **More › App Language** on an iPhone. It is for the texts you see, and for what is said where nothing tells which language you want, such as an alert. What you speak is separate: you are answered in the language you ask in.

**Chinese:** Jarvis can detect Mandarin and English automatically. With **Understand Chinese** enabled in **Settings › Speech** or **› Phone**, the Mac uses Apple’s speech model for Mandarin, both for its own microphone and for your phone, and answers in Simplified Chinese. At the Mac, the words appear in the bar when you pause, not while you speak. Aurafall asks for this when you set it up, and downloads what it needs by itself.

**A copy of your own:** `AURAFALL_APP_NAME="Jarvis" AURAFALL_BUNDLE_ID="local.jarvis.app" ./scripts/bundle.sh` builds one under another name. Don't run both at once: they share the shortcut, Esc Esc and the phone connection.

## Unlocking by voice

Say "Hey Jarvis, unlock my Mac" in one breath, into your paired phone or at the locked Mac. At the Mac you can also say "Hey Jarvis", wait for the screen to light up, and then ask. Add "and open Notes" to go straight on. If your Mac understood something else, it tells you what to say. Set it up in **Settings › My voice**:

1. Choose **Only me** or **People I add**, and read the sentences aloud.
2. Under **Unlock with my voice**, type your Mac's password and click **Save**. macOS checks it first.
3. Click **Try it.** Your Mac locks and unlocks itself a few seconds later. Stay at the Mac for this, in case you have to sign in yourself.
4. To ask at the Mac itself, also switch on **Listen for its name** in Settings › Speech.

macOS has no way for an app to unlock the screen, so Aurafall types your password on the lock screen for you. The screen lights up as soon as it hears its name in your voice, to save time.

This is new, and has worked on the real lock screen of one Mac so far (macOS 27.3). Click **Try it** before you count on it.

- **Only your voice can do it,** not that of people you added, and it has to match much more closely than for other requests. Tested with recordings of 40 people, 1 of about 30,000 strangers got through with one second of speech and none with two. Words typed on a phone never unlock your Mac, and Claude can't ask for it either. But a relative who sounds like you, a good recording or an AI copy of your voice may get through. If that worries you, leave it off.
- **You may have to say it twice,** about 1 time in 10, and more often next to a very loud fan or with only "unlock my Mac". After five tries that weren't surely you, it stops until you sign in yourself.
- **A locked Mac listens for nothing else.** Ask it for something else, and it only tells you that it's locked. If the bar is still listening when you lock your Mac, it stops.
- **A newly recorded voice needs your password once more,** so nobody can add theirs.
- **Your password stays on your Mac,** in its Keychain. It goes only to macOS's own lock screen, and typing stops at once if anything else comes up. It is never logged, shown or sent to an AI.
- **It doesn't work after a restart** until you have signed in once, or while your Mac is asleep.
- **It stops after two failed tries** until you sign in yourself, so macOS doesn't lock you out. If you change your password, it removes the old one and asks for the new one.

## Scheduled tasks

A task is done once, at a set time or when a condition is met. It has four parts:

| | Example |
|---|---|
| **When** | my GPT usage has reset |
| **Then** | send "Continue" in my ChatGPT chat |
| **Check** | every 5 minutes (not for a set time) |
| **Give up** | after 2 hours |

Say it, from your phone too, or fill it in under **Settings › Tasks**. If something is missing, Aurafall asks. It reads all of it back, and nothing starts without your yes. Until it starts you can edit or cancel it there, or say "give it another hour" or "cancel the GPT task".

- **Where it can look:** an app's window, a web page open in a tab, a folder such as Downloads, or the usage limit of ChatGPT and Codex. It looks without bringing anything to the front. What it finds goes to Claude's small model, Haiku, which only says whether the condition is met. Unsure counts as no.
- **The usage limit** is read from what the ChatGPT app writes down on your Mac, so it takes no AI and Aurafall simply waits for the reset. This isn't a documented feature of ChatGPT and may stop working.
- **You confirm once.** After that Aurafall doesn't ask again. A message is sent only if exactly those words are in the field and the right chat is open; otherwise it is skipped and you are told. Other steps that send, buy or delete go ahead if they are plainly part of the task you confirmed, which Claude's bigger model, Sonnet, checks. Something you never agreed to is left out, and you are told. Only if you are talking to Aurafall at that moment does it ask first.
- **If you're using the Mac** when it starts, it waits until you leave the mouse and keyboard alone for 3 seconds. The stop button and <kbd>Esc</kbd> <kbd>Esc</kbd> end it.
- **Your Mac stays awake** until the task is over, unless you turn that off, and until the battery is as low as chosen under Stay awake or the Mac gets too hot. It has to be unlocked, with Aurafall open. With the lid closed, turn on Stay awake too.
- **If it didn't happen in time,** the task expires and Aurafall tells you, also if it couldn't look.
- **Shortcuts** keep a task under a number from 10 to 99: "Make shortcut 27: when my GPT usage has reset, send Continue in my ChatGPT chat. Check every 5 minutes, give up after 2 hours." It can also start right away or at a time of day. Saving it starts nothing. Later, say or type just "27" (or "shortcut 27", "二十七"), on the Mac or your phone: Aurafall reads it back and starts it after one yes. Change, move or delete one by voice or in **Settings › Tasks**; a task already waiting keeps the version you confirmed.

## Chat alerts

Aurafall follows jobs and messages it starts. **Settings › Notifications › Chat alerts** adds chats you started yourself in the supported Mac apps. The setting is off at first, and each app has its own switch.

| App | What it follows |
|---|---|
| Claude | Every chat in the list, and Claude Code in the app. The list has to be showing |
| ChatGPT | The chat that is open, and longer work, also in the background |
| DeepSeek Harness | Every chat in the list |
| Orca | Every chat and agent |
| Terminal | Claude Code and Codex |

- The scanner pauses for **five seconds between passes**. It reads local status without switching windows. A chat can begin and finish between passes, and the scanner skips work that was already finished.
- **Input alerts** can announce a question or a request for approval once per pause, even when you have the chat open. Jarvis keeps tracking structured prompts until the agent continues or the task ends. When it can read the latest completed reply, Jarvis can also recognize some direct clarification questions in plain text.
- **Completion alerts** are quiet for the chat you are looking at. If you have left the Mac, Jarvis routes the alert to your phone. It reports a stop or failure when the app shows the difference, and says it could not confirm completion when the evidence is unclear.
- An alert can say the full chat title if it fits. When the title is cut off, the alert uses the agent and location or a complete title already seen for that chat.
- Jarvis checks local titles, statuses, and available reply endings. It sends the short alert to your phone. Browser chat sites are outside the scanner's coverage.
- **An update of one of these apps can break this,** because they have no official way to ask.

**When your usage has reset:** switch on **Tell me when my ChatGPT or Claude usage has reset** in the same place. You hear it once for each five hours or week, if you had used at least half. ChatGPT and Codex write the time down on your Mac, and Claude sends it along with its answers, so nothing is opened for it.

**Quiet hours:** switch them on in **Settings › Notifications** and choose from when to when, also over midnight. Then alerts wait until they are over, and more than two about chats become one sentence. There are no chimes, no "hi" and no "one moment". What you ask for is still answered, quietly, but a task you scheduled earlier only shows its result. A moon in the bar shows that it is quiet.

## Safety and privacy

- **A paired phone can do everything Aurafall can,** and that is nearly everything on your Mac. Only pair your own phones, and click **Remove** in Settings › Phone if you lose one. Codes work once, for five minutes. When a phone's request needs your OK, Aurafall waits for a clear yes and never goes ahead by itself. Lock Screen shortcuts on iPhone and optional headset sessions on Android can let someone else issue commands while the phone is locked; choosing **Only me** in Settings › My voice keeps most people out.
- **Screenshots go to Claude, or to the [other AI](#other-ais) you chose.** Most requests include one, so close anything private first.
- **Your Mac watches for a button by itself.** For that it reads the list of what is in the front window, or a picture of it if the app gives out no list. That picture is neither kept nor sent.
- **You choose what it asks about.** In **Settings › Confirmations** each kind of step has its own setting: **Ask me** waits for your yes, **Countdown** goes ahead by itself after 10 seconds unless you say no, and **Don't ask** just does it. At first it asks before spending money and deleting for good, counts down before sending, closing unsaved work and starting coding agents, and starts your own task shortcuts at once. Answer in your own words: “sure, go for it”, “nah, leave it”. What isn't plain is read by the AI you chose, and nothing goes ahead meanwhile. For money and deleting only a clear yes counts. There is a second choice for your phone, or while you're away: at first it asks about all of it there except your own task shortcuts. A countdown on your phone is silent, vibrates once and shows the seconds left. From a locked phone it always asks, and also where nobody could see a countdown, such as with the app closed or on an iPhone. Think twice about **Don't ask** for sending: if it mishears a name, nobody stops the message.
- **Waking it by name keeps the microphone on,** so macOS shows its orange dot. What it hears is turned into text on your Mac and forgotten unless it has "hi" or "bye" and the name in it. If it listens only to you, what others say isn't even turned into text. Once awake it follows voices about as near as yours, but someone close by can still set it off. On a locked Mac the name is only good for [unlocking it](#unlocking-by-voice).
- **Stay awake with the lid closed or a black screen leaves your Mac unlocked,** because Aurafall can't use a locked Mac. It locks when someone opens the lid, or touches it while the screen is black. This needs no password. Until then only your own recorded voice can wake it by name, and nobody's can if it listens to everyone. It says nothing aloud unless you woke it that way, and anything that needs your OK waits for a yes from your phone. Don't put your Mac in a bag while it's on: it keeps running. With the lid closed it ends sooner when the Mac gets hot. Without those two switches **Stay awake** only keeps the Mac and its screen on, and never covers or locks anything.
- **You choose whom it listens to** in **Settings › My voice**: everyone (as it comes), only you, or you and people you add by name.
  - Each of you reads 12 short and long sentences aloud, which takes about two minutes, and then four more to test it. They are different every time, and **Train more** adds another round to what it knows. If you turn on **I also speak Mandarin**, some of them are in Mandarin.
  - A voice sounds different through a phone. So do the same once in the phone's app: on Android it is on the "Hey Jarvis" page under **Teach your Mac your voice**, on an iPhone under **More › Teach Your Mac Your Voice**. That only counts for this phone, and never for unlocking the Mac.
  - **Learn from voice requests** in **My voice** lets Aurafall adapt to your Mac microphones and each paired iPhone separately. With voice checks on, it looks for at least two seconds of clear speech that strongly matches your original training. After three qualifying requests on an input, its average can help with borderline matches. A similar voice can still be mistaken for yours. Learning keeps only an average and count on the Mac, never additional audio. It cannot change voice unlock.
  - **More › Teach Your Mac Your Voice** on iPhone shows the count for that iPhone and lets you pause learning there. Turning learning off on the Mac stops using and updating all averages. **Reset voice learning** clears all averages and keeps manual training. Changing a recorded profile also clears the averages.
  - Everybody else is left out, even while you talk, except when they say "stop". If they talk the whole time, a few of their words can still slip in. With several people, Claude is told who said what.
  - If it isn't sure it was one of you, it does nothing and says so. "Hi Jarvis" and "bye Jarvis" still work then.
  - It isn't a lock: someone who sounds like you, a recording or an AI copy of your voice can get through, and now and then so can a word or two from somebody else.
  - Your Mac keeps numbers that describe each voice and three seconds of its sound, and sends them nowhere. **Delete** removes them.
- **The timing log is off until you turn it on.** It has the names of apps and websites, the kinds of steps and their times, never what you said, typed or were told. It is encrypted on your Mac and kept for 7, 30 or 90 days. An exported file is not encrypted. You can delete it at any time.
- **A settings file isn't encrypted.** You choose what goes into it. It never holds passwords, keys, permissions, paired phones, your voice or whose voice counts. Custom instructions, memory and your comments on replies are only in it if you switch on **Private notes**. Only import files you trust: some of the text becomes part of Claude's instructions, so read what is shown before you click **Import**.
- **It can make mistakes.** Keep an eye on it, especially with anything important.
- Memory and settings stay on your Mac. Usage counts toward your Claude plan, or is billed by the other AI you chose, and toward your ChatGPT plan if you use Codex. While you take a break, Aurafall sends Claude a few words about once an hour, for up to eight hours, which uses less than starting Claude again.

## Optional extras

- **Live view** gives read-only advice about a changing screen. Enter an OpenAI API key in Settings › General › Live view, turn off the mic and away mode, then type `/live Where is the export button?` in the Mac bar. It sends your question and up to four JPEGs of the display under the cursor to OpenAI in 15 seconds. Close sensitive windows first. API charges apply separately from Claude and ChatGPT subscriptions. The key stays in memory for this launch. Clear it to disable Live view. Double Escape stops the session. Regular requests continue using Claude. [Realtime WebSocket guide](https://developers.openai.com/api/docs/guides/realtime-websocket)
- **Mandarin phone replies** come in the natural Mandarin voice, or with the phone’s own speech engine. When the natural voice isn’t there yet and one of the Mac’s own is unavailable or takes longer than 2.5 seconds, the phone can read the text itself. Aurafall skips the slow Mac voice for the next minute. Make sure the phone has a Mandarin voice installed.
- **Send last reply** in Settings › Phone makes the last completed answer available to one paired phone. Check the device name before sharing. Pending confirmations stay where they are.
- **Recent screen frame** in Settings › General controls local screen buffering during model requests. Turn it off to use individual screenshots. An active stream keeps one recent frame, stops after ten seconds without a capture request, and closes at the end of a turn. The preview and the model use separate coordinate mappings.
- **Fast** skips extra waits after verified app activation and accessibility value changes. It also shortens small pointer moves and the gaps between typing packets. Choose Balanced if an app struggles with quick typing. Unverified steps keep the normal wait. Press Escape twice to stop. Moving the mouse during a gesture interrupts the remaining movement and releases a held button.

- **Codex jobs** need the [Codex CLI](https://github.com/openai/codex), signed in.
- **Spoken replies** use [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) through [FluidAudio](https://github.com/FluidInference/FluidAudio) (both Apache-2.0). Mandarin has its own natural voice (240 MB), which comes with **Understand Chinese**; until it is there, the Mac's voice reads. Change the voice, including the one for Mandarin, how fast it talks (0.5× to 2×, also on your phone) or turn it off in Settings › Speech. During a conversation, start speaking to pause a Kokoro reply. Say “wait” to quiet it or continue with your next request. Aurafall checks the speaker according to **Settings › My voice** before taking a request. It resumes after a hesitation like “um” or a voice it doesn’t recognize. Anyone can say “stop”. In standby with wake by name and voice checks enabled, your recognized voice can silence a reply on an unlocked Mac. Say the wake name to start a new request. Apple’s fallback voices don’t support spoken interruptions. Press Escape twice to stop the task and speech.
- **Voice** shows your words live with Apple's speech recognition, then gets the final text from [Cohere Transcribe 2.0 Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml) (English, Apache-2.0) on the Neural Engine, also through FluidAudio. That one copes better with mumbling, whispering and single words; where the two differ, Claude gets both. It downloads once, the first time you use the mic (about 450 MB); until then Apple's text is used. The bar then shows in grey what it understood, until the reply is there. If you listen to **Only me** and somebody else talks too, you only see that, never their words. Your words go to Claude as soon as you pause, so it can answer sooner; it is taken back if you go on within about a second. If you start with an app or a well-known site ("open Terminal and…", "go to GitHub and…"), it opens while you are still talking; everything else waits until you have finished.
- **Telling voices apart** and noticing when you have finished talking use small models that come with the app: ReDimNet2+ and VoxLock (both Apache-2.0) and Silero VAD (MIT). [More about them](../Assets/README.md).

## Development

```
Sources/Aurafall/     the app: bar, screen reading, control, agents and voice
Tests/AurafallTests/  unit and end-to-end tests
Phone/                the web app for phones: plain HTML, CSS and JavaScript
iOS/                  the native SwiftUI companion and widget
Android/Jarvis/       the Android app, in Chinese and English: Kotlin and Compose
Android/archive/      the earlier Aurafall for Android, kept for reference
scripts/install.sh    builds Aurafall.app and puts it in Applications
scripts/bundle.sh     only builds and signs it, into build/
docs/                 the guide, and how the phone link works
Assets/               logo and illustration
```

Run `scripts/release.sh` for a timestamped Mac app and ZIP in `build/`. It defaults to the installed app identifier (`local.aurafall.app`). Set `AURAFALL_BUNDLE_ID=local.aurafall.unified` for the separate test identity. The script preserves earlier releases and runs `--check-bundle` before packaging and after extraction. This offline startup check loads the four bundled Core ML models, verifies the phone files and exercises command routing and tool registration. It exits before registering shortcuts or starting the agent.

For mobile packaging and test instructions see the [mobile release checklist](mobile-release.md).

For the complete local release check, run `scripts/integrate.sh`. It needs the [OSWorld setup](osworld.md), Bun with Chromium, the [Android toolchain](../Android/Jarvis/README.md) and the local speech models, which may download on first use. It runs the Swift suite, the synthetic OSWorld loop, desktop challenge checks, voice playback into transcription, phone browser tests, portable iOS tests on macOS, Android and iOS client tests against the Mac server, and builds both deliverables. It does not provision a VM, invoke a paid model or install either app.


For timing in Instruments, record the Points of Interest or os_signpost instrument and filter by `app.aurafall` and `Latency`. The intervals cover Tool, Transcription, Accessibility and Capture. Events include SpeechPause, Route, ModelWrite, Input, LiveFrame, ReusedTranscript, Stop and Takeover. These signposts contain no request text, keys, screenshots or audio.

The `agent_results` tool accepts an optional list of job `ids` and `first: true` to return on the first selected completion, including a failure. Omit these fields to wait for all existing jobs. Overlapping project folders are still rejected.

[Comparison method and measurements](skydive-comparison.md) · [Local reaction test](../scripts/visual-reaction.html)

```bash
swift test                                   # unit tests
AURAFALL_E2E=1 swift test --filter e2e       # uses real Claude and Codex accounts
AURAFALL_E2E=1 swift test --filter e2eVibeCoding   # 15 developer chains: real Claude, pretend Mac, with timings
bunx playwright@1.65.2 install --only-shell chromium   # once, for the next one; needs Bun (https://bun.sh)
AURAFALL_E2E=1 swift test --filter e2ePhoneApp     # the phone app in a headless browser with a fed microphone, no Claude
AURAFALL_E2E=1 swift test --filter e2eAndroidApp   # the Android app's network code with the Mac's real server, no Claude
AURAFALL_E2E=1 swift test --filter e2eIOSApp       # iPhone simulator against the same server
```
