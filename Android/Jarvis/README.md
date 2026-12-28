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

Just talk: the Mac works out the language (`X-Language: auto` in `/v1/say`). It detects Mandarin and English.
An older Mac can't do that (its state has no `"auto": true`). Then choose 普 (Mandarin), or EN next to the big button before you talk; it also applies to the headset button. A request that is sent again keeps its language. The texts of the app follow the phone's language; sentences from the Mac appear as they come.
The phone understands no speech itself. It only reads a reply aloud if the Mac sends no recording, and says so if it has no voice for that language.

## "Hey Jarvis"

Off at first. Switch it on with the sound wave button at the top, which opens a page with everything it needs.

- **"Hey Jarvis" begins a conversation, "Bye Jarvis" or 拜拜 ends it.** It says hi and bye back, or vibrates if the phone is on silent. In between it listens to everything and sends it at each pause. After 2 minutes without a word it ends by itself, but not while the Mac is working.
- **A floating bar** over other apps shows which it is. Tap it to begin or end, drag it, or hold it to talk. The big button in the app does the same.
- **If the Mac hears the name too, only the Mac answers.** The phone asks it first (`POST /v1/wake`), which also stops most false alarms.
- **It works with the screen off and the phone locked,** as long as the app was opened since the phone started. Then a spoken yes doesn't count, as anyone near it could say it.
- **The microphone stays on.** What it hears stays on the phone until it notices the name. In a quiet room the models don't even run (`Stir` in `WakeWord.kt`). Calls stop it.
- **On silent, results of tasks** come as a notification and a buzz. On a locked phone they only say that there is news.
- The name is fixed: the model only knows "Hey Jarvis" and what sounds close to it.

It uses [openWakeWord](https://github.com/dscripka/openWakeWord) by David Scripka. **Its models are licensed CC BY-NC-SA 4.0, for non-commercial use only**, unlike the MIT code here. They aren't in this repository: the build downloads them and checks them.

Measured with computer voices and 5.4 hours of people reading aloud (LibriSpeech dev-clean): "Hey Jarvis" is noticed 150 of 160 times and "Hi Jarvis" 200 of 240, with 3 false alarms, before the Mac listens again. Further away or in a noisy room it misses more.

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
