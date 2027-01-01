# Jarvis for iPhone

The iPhone version of [Jarvis for Android](../Android/Jarvis/README.md): hold a button, say what your Mac should do, and hear what happened. It works in the app, from Control Center, the Lock Screen, the Action button and Siri, also while the iPhone is locked.
You need iOS 26 or newer. Direct pairing uses iroh. Tailscale remains available for older Macs.

## Put it on your iPhone

It isn't in the App Store, so Xcode on your Mac installs it. A free Apple Account is enough; iOS then stops opening the app after 7 days, and you repeat step 4.

1. In Xcode, open **Settings › Apple Accounts** and add your Apple Account.
2. Create `iOS/Config/Local.xcconfig` with your own team and an id nobody else uses. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   APP_ID = com.example.jarvis
   ```

3. Connect the iPhone by cable and tap **Trust**. On the iPhone, switch on **Settings › Privacy & Security › Developer Mode**.
4. Open `iOS/Jarvis.xcodeproj`, choose your iPhone at the top and press **Run**.
5. The first time, iOS doesn't trust the app yet: on the iPhone, open **Settings › General › VPN & Device Management**, choose your account and tap **Trust**.

## Connect it

On the Mac, open **Aurafall › Settings › Phone**, switch it on and click **Show a code**. Choose **Phone app** with **Connect without Tailscale** enabled (older Macs call this **Android**). On the iPhone, tap **Scan Code** and confirm the connection. To use Tailscale, choose the browser code and sign in to Tailscale on both devices. The code works once, for 5 minutes.

A page can also open the app with `jarvis://pair?host=<mac>.<tailnet>.ts.net&code=<code>` (or `aurafall://`). The app then asks before it connects.

## Good to know

- **Without opening the app:** add the **Talk** control to Control Center or the Lock Screen, or choose it under **Settings › Action Button › Controls**. Two soft notes mean that it listens. A yes only counts in the open app, because anybody can use Talk on a locked iPhone. A no works everywhere.
- **Headphones:** iOS doesn't let an app start recording with their button, unlike Android. The Action button is the closest thing.
- **Waiting for the reply:** iOS can suspend the app between recording and playback. Reopen it for delayed replies.
- **Reconnecting:** After a network switch, Jarvis refreshes the stream of Mac updates separately from any command or audio upload. While waiting for a reply, the delay between retries is capped at two seconds, plus connection time. If iOS suspends Jarvis, open the app to catch up.
- **Typed requests:** the reply is read out only if the iPhone isn't on silent. Lock the iPhone and it waits in the app instead.
- **English and Mandarin** are detected automatically on compatible Macs. Enable **Understand Chinese** on the Mac. Choose a fixed language in **More** if needed.
- **App language:** the texts follow the iPhone's language. **More › App Language** opens the app's page in the iPhone's Settings, where **Language** lets you choose another one. What you speak is a separate choice.
- **The Mac's settings:** **More › Settings of** your Mac shows the pages that the Mac offers to phones, as on Android. Settings that guard the Mac need Face ID, Touch ID or your passcode first.
- **Your voice:** in **More › Teach Your Mac Your Voice** you read 12 sentences aloud for the Mac to learn from, and 4 more to test it. Only the owner of the iPhone can begin.
- **Countdowns:** what the Mac does by itself after a countdown shows the seconds left, and **No** stops it. A locked iPhone, or one with VoiceOver, gets an ordinary question instead.
- **Quiet hours:** while they last on the Mac, nothing in the app makes a sound by itself.
- **Hands-free** uses on-device English speech recognition. Tap the waveform and allow access, then say “Hi Jarvis” or “Hey Jarvis”. Anyone nearby can wake it. Say “Bye Jarvis” to return to standby, or tap the waveform to stop the microphone. Two quiet minutes while idle also return it to standby. The Talk button works too: it begins a conversation without the name, and during one a tap sends what you are saying, or ends the conversation if you are silent. You can talk over a reply: the app takes its own voice out of the sound and asks the Mac whether the rest are somebody’s words. If they are, the reply stops, and what was said from the first word on is the next request. Bring the app to the foreground to approve. After a call, Jarvis waits for iOS to allow recording and for any reply to finish. It returns to standby, so a fresh greeting is required. If the microphone is busy, it retries four times over about four seconds. Tap the slashed mic on the Lock Screen or the waveform in Jarvis to cancel a pending restart. If iOS does not permit recovery, turn hands-free back on manually. **More › Help › What Happened Lately** shows when it recognized its name, without sound or words.
- **Live voice** sends fragments while you speak. In a pause, the Mac prepares a transcript and says whether the sentence is whole. A whole one is sent after 600 ms, an unfinished one after 2 seconds. If you hold the button, it is sent when you let go. If streaming fails, the same request can be sent as a complete recording.
- **Screen viewing** uses HEVC video on direct connections and individual pictures on older connections. Close private windows before watching.
- **Completion alerts** appear in the conversation until you clear them. Use **More › Enable Completion Alerts** to also get them as generic notifications. Open Jarvis for the full text. While Jarvis is closed, it looks for them whenever iOS allows it, which can take a while. If you swipe Jarvis away in the app switcher, it stops looking until you open it again.

## Hands-free and shortcuts

- **More › Teach This iPhone “Hey Jarvis”** stops hands-free and opens an optional 20-phrase practice session. Record eight greetings, eight goodbyes and four unrelated phrases. This iPhone keeps normalized frequency patterns in its protected cache only if the held-out examples pass. Audio is not saved. Choose **Forget My Wake Patterns** to remove them. These patterns help classify near matches from English speech recognition. They do not authorize requests or identify the owner.
- **Check Uncertain Greetings on Mac** is off by default. When enabled, the paired Mac can receive up to two seconds of nearby audio for a possible greeting during standby. The microphone continues listening while it checks. A positive answer wakes Jarvis and cannot itself trigger a task. The setting resets when the app process ends or the Mac is removed.
- Expand the Dynamic Island for **Talk** in standby, **Done** during a conversation, or **Stop Jarvis**. **Mic Off** ends hands-free locally, leaving work on the Mac alone. **Stop Jarvis** ends hands-free and stops the current Mac task. The Island also shows when hands-free is paused, the Mac is reconnecting or Jarvis is speaking. Headphones with Siri can use “Talk to Jarvis”.
- To share a pairing link, create a shortcut in Shortcuts with **Show in Share Sheet** enabled. Accept text or URLs and pass Shortcut Input to **Review Jarvis Pairing Link**. Confirm the Mac in Jarvis. Sharing alone never pairs.
- During a conversation the iPhone can begin streaming recognized ordinary speech after 1.7 seconds or a 330 ms pause, matching Android’s thresholds. The Mac can prepare a transcript before the request is submitted. The same 600 ms, 1 second and 2 second end-of-speech rules still apply.

## Work on it

```bash
python3 Android/Jarvis/mock_mac.py    # a pretend Mac; explains itself at the top
xcodebuild test -project iOS/Jarvis.xcodeproj -scheme Jarvis -destination 'platform=iOS Simulator,name=iPhone 17'
```

In the simulator, open `jarvis://pair?host=127.0.0.1:47616&code=Ab3dE6gH9k` to connect to the pretend Mac. Debug builds hear the file in `JARVIS_HEARS` (16 kHz mono 16-bit samples) instead of the microphone.
The app icon is `iOS/App/AppIcon.icon`; Icon Composer, which comes with Xcode, opens it.

## Distribution

Read the [mobile release checklist](../docs/mobile-release.md) before distribution. Pairing requires explicit consent to AI sharing, including upgrades from older versions. **Practice confirmations** works without a Mac or network. For the protocol tests on macOS, run `scripts/test-ios-host.sh` from the repository root.
