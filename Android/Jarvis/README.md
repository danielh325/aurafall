# Jarvis for Android

Jarvis is based on [Aurafall for Android](../archive/Aurafall/README.md) by Eunchan (Daniel) Hwang, open source under the [MIT license](../../LICENSE). It is a separate app with Chinese added. It has its own name and id, so both can be on one phone, and the original is kept in `Android/archive/Aurafall`.

**For Chinese,** switch on **Understand Chinese** on the Mac, in **Settings › Phone**. The Mac needs a version that has that switch; an older one hears Chinese as English.

Press the button on your headphones, say what your Mac should do, and hear what happened. It works while the phone is locked in your pocket.
You need Android 10 or newer (12 or newer to use a Bluetooth headset's own microphone), and [Tailscale](https://tailscale.com) on the phone and the Mac.

## Put it on your phone

You need a JDK (17 to 25) and the Android command-line tools in `~/Library/Android/sdk`.

1. On the phone, open **Settings › About phone** and tap **Build number** seven times (on Xiaomi: **OS version**). Then switch on **USB debugging** in **Developer options**. Xiaomi, Oppo and Vivo phones also need **Install via USB** there.
2. Connect the phone by cable and allow the Mac when the phone asks.
3. In this folder, run:

   ```bash
   ANDROID_HOME=~/Library/Android/sdk ./gradlew installRelease
   ```

Or run `assembleRelease`, copy `build/outputs/apk/release/Jarvis-release.apk` to the phone and open it there. Android then asks you to allow installs from that app.

The app is signed with the debug key on your Mac, so later versions have to be built on the same Mac, or you remove the app first.

### Without a cable

Build with `assembleRelease`, put `Jarvis-release.apk` where the phone's browser can download it, and open the download. Android asks once to allow installs from that browser.
HyperOS may warn about an app from outside its store, or refuse until its extra protection for installs is switched off. A newer version installs over the old one and stays connected to your Mac.

## Chinese and English

Choose 中 or EN next to the big button before you talk. It starts with the phone's language, is remembered, and also applies to the headset button. While the Mac has nothing to do, the notification can change it too.
It tells the Mac which language you speak or type (`X-Language` in `/v1/say`), and a request that is sent again keeps its language. The texts of the app follow the phone's language; sentences from the Mac appear as they come.
The phone understands no speech itself. It only reads a reply aloud if the Mac sends no recording, and says so if it has no voice for that language.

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

Debug builds can pair with `http://10.0.2.2:47616/#pair=Ab3dE6gH9k` in the emulator, after `adb shell pm grant app.jarvis.phone android.permission.ACCESS_LOCAL_NETWORK`. They hear `files/say.pcm` (16 kHz mono 16-bit) instead of the microphone if it exists.
