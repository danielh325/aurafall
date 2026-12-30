# Jarvis for Android

Jarvis is based on [Aurafall for Android](../archive/Aurafall/README.md) by Eunchan (Daniel) Hwang, open source under the [MIT license](../../LICENSE). It is a separate app with Chinese added. It has its own name and id, so both can be on one phone, and the original is kept in `Android/archive/Aurafall`.

**For Mandarin,** Jarvis uses **Understand Chinese** in **Settings › Phone** on the Mac. With that enabled, the phone can use automatic language detection for Mandarin and English.

After pairing, choose **⋮ › Enable headset session**. Press the button on your headphones, say what your Mac should do, and hear what happened. It works while the phone is locked in your pocket.
You need Android 10 or newer (12 or newer to use a Bluetooth headset's own microphone), and [Tailscale](https://tailscale.com) on the phone and the Mac.

## Put it on your phone

You need a JDK (17 to 25) and the Android command-line tools in `~/Library/Android/sdk`.

1. On the phone, open **Settings › About phone** and tap **Build number** seven times (on Xiaomi: **OS version**). Then switch on **USB debugging** in **Developer options**. Xiaomi, Oppo and Vivo phones also need **Install via USB** there.
2. Connect the phone by cable and allow the Mac when the phone asks.
3. In this folder, run:

   ```bash
   ANDROID_HOME=~/Library/Android/sdk ./gradlew installPersonal
   ```

Or run `assemblePersonal`, copy `build/outputs/apk/personal/Jarvis-personal.apk` to the phone and open it there. Android then asks you to allow installs from that app.

The personal APK is signed with the debug key on your Mac, so later versions have to be built on the same Mac, or you remove the app first.

### Without a cable

Build with `assemblePersonal`, put `Jarvis-personal.apk` where the phone's browser can download it, and open the download. Android asks once to allow installs from that browser.
HyperOS may warn about an app from outside its store, or refuse until its extra protection for installs is switched off. A newer version installs over the old one and stays connected to your Mac.

## Mandarin and English

The texts of the app are in English or Chinese, like the phone or as chosen under **⋮ › App language**. What you speak is a separate choice.

Just talk: the Mac works out the language (`X-Language: auto` in `/v1/say`). It detects Mandarin and English.
An older Mac can't do that (its state has no `"auto": true`). Then choose 普 (Mandarin), or EN next to the big button before you talk; it also applies to the headset button. A request that is sent again keeps its language. The texts of the app follow the phone's language; sentences from the Mac appear as they come.
The phone recognizes greetings locally. The Mac transcribes requests. The phone can read replies aloud when the Mac sends text alone.

## Hands-free conversations

Use the sound wave button to enable hands-free listening. The microphone stays on while the phone is locked. Calls suspend listening.

- Say “Hi Jarvis” or “Hey Jarvis” to begin, also with a pause between the words. Anyone can wake the phone. The phone glows, answers at once and tells the Mac with an empty `POST /v1/called` and `X-Answers: 1`, so the Mac stays quiet, or gives up the conversation it has just begun. If the phone isn't sure, it sends the last two seconds to `/v1/wake` with `X-Nearly: 1` and goes on listening meanwhile. An older Mac still comes first. Keep talking to skip the greeting.
- The button and floating bar glow during a conversation and turn gray when inactive. A vibration confirms the Mac accepted the request. “Pending” covers thinking and working.
- Say “Bye Jarvis” to end locally, or tap the button or bar. The conversation also ends after two quiet minutes when the Mac is idle. You can talk over a reply: see below.
- The Mac applies its configured voice checks to requests. Unlock the phone before approving an action.

**If "Hey Jarvis" doesn't work,** look at **What happened lately** at the bottom of its page. It lists the last 200 events: heard its name and how sure it was, nearly heard it, asked the Mac again, the microphone was taken by another app, what the Mac made of a request, and how well a voice fit. There is no sound and no word in it. It stays on this phone, left out of backups, until you share or clear it ([Diary.kt](src/main/kotlin/Diary.kt)).

**Talking over a reply:** with "Hey Jarvis" on, the phone keeps listening while it reads a reply out. It takes its own voice out of the sound ([TalkOver.kt](src/main/kotlin/TalkOver.kt), [EchoCanceller.kt](src/main/kotlin/EchoCanceller.kt), the same method as on the Mac). [Silero VAD](https://github.com/snakers4/silero-vad) (MIT), which the build downloads, notices whether there is a voice in what is left. Then `POST /v1/overheard` asks the Mac whether the words are somebody's own or only a rest of the reply. If they are, the reply stops, and what was said from the first word on is the next request. Over an alert nobody asked for, only the name counts. An older Mac can't tell, so then only "Hey Jarvis", "Bye Jarvis" and the button stop a reply.

Audio travels in 16 kHz mono PCM fragments to `POST /v1/audio`. During a conversation, the phone first buffers enough audio to check for a greeting or goodbye. Short requests can stay on the phone until 330 ms of quiet. A pause lets the Mac prepare a transcript. Speech that resumes invalidates the preview. In each pause the phone asks the Mac whether the words so far are a whole sentence (`POST /v1/audio/whole`): then 600 ms of quiet end the request, after "open Instagram and then" 2 seconds, and 1 second while it doesn't know. An older Mac doesn't say, and it stays at 600 ms. Then, or after a manual stop, `/v1/say` submits the request. If the stream fails, the phone can send the full recording with the same request ID.

The build downloads and checks the [openWakeWord](https://github.com/dscripka/openWakeWord) models by David Scripka (CC BY-NC-SA 4.0, non-commercial use). On top of them the app uses two small classifiers of its own, and either is enough:

- `assets/greetings.bin` knows the greeting said in one go. It was trained on synthetic greetings, sound-alike phrases and [LibriSpeech](https://www.openslr.org/12) recordings (CC BY 4.0).
- `assets/greetings-2.bin` also knows pauses between the words, more accents, and muffled sound. No person was recorded for it either: its greetings come from [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) (Apache-2.0) and macOS voices, with rooms, noise and pauses added by calculation, and its counterexamples from sound-alike phrases and LibriSpeech.

Both read 16 successive 96-value embeddings and hold little-endian float32 weights and biases: a 48-unit ReLU layer, then three output scores (other speech, Hi/Hey, Bye), in output-major order. `GreetingTest` runs them on greetings and sound-alikes from voices neither was trained on.

**If it often misses you,** teach it on its page: the sound wave button, then **Teach this phone “Hey Jarvis”**. You say the phrases twenty times, about two minutes. The phone fits only the last layer to your voice, and keeps it only if it then understands you at least as well on phrases it set aside, and doesn't wake more often at the examples of other speech in `assets/bank.bin` (made like the training sounds above). The recordings stay in memory and are gone afterwards; what remains is 147 numbers on this phone, left out of backups. **Forget my voice** removes them. This is separate from teaching the *Mac* whose voice it is.

## See the Mac's screen

The screen button at the top shows the Mac's screen as it changes, about once a second. Pinch or tap twice to zoom, tap once to hide the buttons, and turn the phone for a larger picture. You can talk, stop and say yes there too.
It only runs while you look: leaving the app or locking the phone ends it, and nothing is stored. The Mac shows who is watching, with a Stop button, and leaves out password apps.

## Connect it

On the Mac, open **Aurafall › Settings › Phone** (or Jarvis, if your copy on the Mac has that name), switch it on and click **Show a code**. Scan it with the phone's camera, tap **Open in the app** on the page that opens, then **Connect**. The code works once, for 5 minutes.

If the page doesn't offer that, copy its address (`https://….ts.net/#pair=…`) and paste it in the app, or share it with Jarvis.

A page or QR code can open this app directly with `jarvis://pair?host=<mac>.<tailnet>.ts.net&code=<code>`. `aurafall://pair?…` works too; if both apps are installed, Android asks which one to use.

On Xiaomi, Oppo, Vivo, Huawei and Honor phones, also follow **⋮ › Help** in the app. Otherwise the phone may close Jarvis or Tailscale in your pocket.

## Work on it

```bash
./gradlew testDebugUnitTest    # the logic
python3 mock_mac.py            # a pretend Mac for the emulator; explains itself at the top
```

Debug builds can pair with `http://10.0.2.2:47616/#pair=Ab3dE6gH9k` in the emulator, after `adb shell pm grant app.jarvis.phone android.permission.ACCESS_LOCAL_NETWORK`. They hear `files/say.pcm` (16 kHz mono 16-bit) instead of the microphone if it exists, from the start each time they begin to listen.

## Distribution

Read the [mobile release checklist](../../docs/mobile-release.md) before distribution. The separate `bundleRelease` task produces a Play bundle and never defaults to the debug key. Pairing requires consent to AI sharing. Typing needs no microphone permission. The headset session is optional and must be enabled again after it stops.
