# Jarvis for Aurafall privacy policy

**Publisher draft. Do not publish until the publisher confirms the identity, support contact, effective date, provider settings and retention schedule.**

## What the app does

Jarvis lets you send requests to Aurafall on your own Mac and see or hear the results. A paired device can control the Mac. Only pair devices you trust. Practice confirmations works without a Mac. Your practice reply is checked on the phone and does not run any command.

## Information used

- **Pairing.** Jarvis uses your device name, the Mac address you select, a single-use code and a connection token. The iPhone camera reads pairing codes locally. You can paste a link instead. Android accepts a link from the browser, clipboard or share sheet. The Mac registers your device so you can revoke it later.
- **Requests.** Your Mac receives typed text, recorded voice, language choice and responses to confirmation prompts. Aurafall transcribes speech on the Mac. It can act in your apps, access files and read screen contents. Close private windows before requesting a task.
- **AI providers.** Aurafall can send your request, transcripts, screenshots, files and tool results to your selected service (Anthropic, DeepSeek, Kimi, OpenRouter or a custom endpoint) and to OpenAI when enabled. Provider processing depends on your Mac configuration and account. Giving a command to send or share material can also deliver it to the recipients you choose.
- **Network and playback.** Tailscale supplies the private connection. Its account and network services process connection information. If the user chooses to connect without it, iroh's public relays and lookup service process IP addresses, public device keys, times and amounts of data, but not the encrypted contents. The phone receives replies and can request a live view of the Mac screen. Device speech services may process reply text if a Mac recording is unavailable. Spoken replies may be audible to people nearby.
- **Background access.** On iPhone, shortcuts can start a recording while locked. Optional hands-free mode keeps the microphone active, checks wake phrases on the phone and sends speech to the Mac during conversations. Anyone nearby can wake it. Tap the waveform to turn it off. Optional completion notifications show the result of the task. On the Lock Screen, iOS hides it unless previews are allowed there. On Android, the optional headset session stays connected and lets a headset or notification start a voice request while locked. Anyone with access to these controls may be able to give commands. Turn off the session in the Android menu or notification. Disable lock-screen shortcuts when you do not need them.

## Storage, controls and removal

The iPhone keeps the connection token in Keychain. Android encrypts the token with a device key and remembers the last used pairing code to prevent reopening it. The phone stores your language preference. The iPhone also keeps the last 24 completion alerts until you clear them or remove the Mac, and how hands-free has worked since you last turned it on. Removing the Mac clears the active pairing on the phone. If you are offline or lose your device, open Aurafall on the Mac and remove the phone under Settings › Phone. Deleting the mobile app alone may leave a device registration on the Mac.

You can revoke microphone and camera permissions in system settings. You can type without permitting microphone access. Remove the Mac to withdraw permission for future requests from this phone. Removal does not erase past work, files, other apps’ records, AI service history or information already sent. Manage those separately on your Mac and in the relevant service accounts.

## Publisher verification before release

Confirm the full legal name and contact channel, deletion request handling time, exact retention of device codes, application caches, server histories, diagnostics and provider data, and any regional rights. Include the eventual reporting channel and how reports are stored, reviewed and deleted. Verify all processors and update the policy before adding analytics, advertising or another AI service. Replace this section with verified public information.
