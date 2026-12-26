# Aurafall for Android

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

Or run `assembleRelease`, copy `build/outputs/apk/release/Aurafall-release.apk` to the phone and open it there. Android then asks you to allow installs from that app.

The app is signed with the debug key on your Mac, so later versions have to be built on the same Mac, or you remove the app first.

## Connect it

On the Mac, open **Aurafall › Settings › Phone**, switch it on and click **Show a code**. Scan it with the phone's camera, tap **Open in the app** on the page that opens, then **Connect**. The code works once, for 5 minutes.

A browser that is already paired doesn't offer that. Copy the page's address (`https://….ts.net/#pair=…`) and paste it in the app, or share it with Aurafall.

On Xiaomi, Oppo, Vivo, Huawei and Honor phones, also follow **⋮ › Help** in the app. Otherwise the phone may close Aurafall or Tailscale in your pocket.

## Work on it

```bash
./gradlew testDebugUnitTest    # the logic
python3 mock_mac.py            # a pretend Mac for the emulator; explains itself at the top
```

Debug builds can pair with `http://10.0.2.2:47616/#pair=Ab3dE6gH9k` in the emulator, after `adb shell pm grant local.aurafall.phone android.permission.ACCESS_LOCAL_NETWORK`. They hear `files/say.pcm` (16 kHz mono 16-bit) instead of the microphone if it exists.
