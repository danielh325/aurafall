# Aurafall everywhere

Talk to your Mac from anywhere: headphones → phone → Mac, and hear what happened.
Everyone works on a branch of their own and adds it to `main` through a pull request.

## Features

| # | Feature | Branch | Status |
|---|---|---|---|
| 1 | Phone link: the Mac serves a small web app to your own phones, paired by QR code | `eco/phone-link` | in |
| 2 | Android app: headset button, works with the screen off | `eco/android` | in |
| 3 | Away mode: keeps working with the lid closed, locks when someone opens it | `eco/away` | in |
| 4 | Listens to everyone, only the owner, or people added by name: leaves out what others say meanwhile, and Claude knows who said what | `eco/voice-check`, `feat/hears-you-better`, `feat/voices` | in |
| 5 | Teach it: about 30 examples of what you want reported, and how briefly | `eco/teach` | in |
| 6 | Long conversations cost about half | the Mac app itself | in |
| 7 | Carries on by itself when the internet drops or the network changes, and does nothing twice | 1, 2 and the Mac app itself | in |
| 8 | Shows you where on the Mac's screen: arrows, boxes, circles and a note that goes away once read | the Mac app itself | in |
| 9 | [iOS companion](../iOS/README.md) with Siri, Control Center, Lock Screen and Action button support | `feat/ios-jarvis` | in |
| 10 | Unlocks the Mac when the owner's voice asks for it, by typing the password on the lock screen | the Mac app itself | in |

The [iOS companion](../iOS/README.md) is built locally. See the [mobile release checklist](mobile-release.md) for store readiness. Controlling the phone itself is outside the scope of this project.

## How it fits together

```
headphones ⇄ phone (web, iOS or Android app) ⇄ Tailscale ⇄ `tailscale serve` (HTTPS) ⇄ 127.0.0.1:47615 in Aurafall
```

Without Tailscale, the phone apps and `DirectLink` find each other with [iroh](https://github.com/n0-computer/iroh-ffi) by their public keys (protocol `aurafall-phone/1`). Each request is the same HTTP on a stream of its own; `Host` doesn't matter there, and there is no web app. The phone's key is kept with its pairing, and its token counts only together with it. A device that isn't paired gets one request, to pair. The code then reads `aurafall://pair?link=<iroh ticket>&code=<code>`, and the answer to `/v1/pair` also has `host`, the Mac's Tailscale name if it is there as well.

The phone only records and plays. Turning speech into text, checking the voice, Claude and the spoken reply all happen on the Mac.

## Phone protocol, version 1

Base address: `https://<mac>.<tailnet>.ts.net`. Every `/v1` request except `/v1/pair` needs `Authorization: Bearer <device token>`.
Every POST needs `X-Aurafall: 1`. Requests whose `Host` isn't the Mac's own tailnet name (or `127.0.0.1:47615`), or whose `Origin` is another site, get 403.
Nothing that changes anything is a GET. Errors are `{"error": "a sentence for the user"}`: 400 not understood, 401 not paired (any more), 403 not allowed, 404 unknown, 411 without `Content-Length`,
413 too long, 415 not a usable recording, 429 too many wrong codes, 503 not ready yet. An error without that JSON comes from Tailscale: the Mac is there, but Aurafall isn't open.
Requests that Tailscale marks as coming from the open internet (Funnel) get 403.

| Request | Body | Answer |
|---|---|---|
| `GET /`, `/app.js`, … | | the web app |
| `POST /v1/pair` | `{"code", "name", "platform"}` | `{"token", "mac"}`; 403 wrong or expired code, 429 too many tries |
| `POST /v1/say` with `X-Request-ID: <uuid>` | `audio/wav` (16 kHz mono 16-bit, up to 60 s), `audio/aac` (ADTS, up to 60 s) or `{"text"}` | `{"status", "heard"}`; status is `accepted`, `stopped`, `nothing` (no words), `notYou`, `bye`, `mac` (see below), or `locked` for a phone that sent `X-Locked: 1` |
| `POST /v1/wake`, perhaps with `X-Certain: 1` | the last 2 s, as for `/v1/say` | `{"status"}`: who answers to "Hey Jarvis", see below |
| `GET /v1/events` | | Server-Sent Events: `event: state`, data as below; a comment line every 15 s |
| `GET /v1/state` | | the same state once |
| `GET /v1/speech/<id>` | | the spoken reply, `audio/wav` |
| `GET /v1/speech/<id>/parts`, perhaps with `X-From: <bytes>` | | the same while it is still being made, so that a phone can begin with the first sentence. Pieces of one byte (1), a length (4 bytes, big-endian) and so much 16-bit mono sound at 24 kHz. The last piece starts with 0 instead; its text, mostly empty, is what the phone has to read itself. After a break, `X-From` leaves out what has arrived. With `X-Sound: adpcm` the pieces start with 2 and take a quarter of the space: IMA ADPCM, each with its first sample (2 bytes, little-endian), the step index (1) and 1 if the last half byte is unused (1); `X-From` still counts 16-bit sound. Also for an agent alert. An older Mac answers 404: then use the one above. With `X-Says: 1` a piece of kind 3 comes just before the sound of each sentence, with its words |
| `POST /v1/confirm` | `{"id", "approve"}` | 204; 409 if it is no longer waiting |
| `POST /v1/stop` | | 204 |
| `POST /v1/unlock` | Paired iPhone, one of `{"key": "<base64 X9.63 P-256 public key>"}` or `{"signature": "<base64 DER ECDSA signature>"}` | `{"approval":true}` during setup, `{"challenge":"<base64>"}` when locked or `{"unlocked":true}` |
| `GET /v1/screen` | | the screen now, `image/jpeg`, password apps hidden |
| `GET /v1/screen` with `X-Live: <uuid>` and `If-None-Match: <ETag>` | | for following the screen: the next picture that differs, with its `ETag`; 204 if nothing changes for 10 s, then ask again; 409 if somebody at the Mac ended it. The UUID stays the same until the phone closes the view. `X-Scroll: <id>` marks the first picture that shows a scroll |
| `GET /v1/screen/video` with `X-Live: <uuid>` | then 5 bytes for each picture | the screen as video, HEVC, as described in `ScreenVideo.swift`. Only over a direct link, as the phone answers while it goes on; the same refusals as above. With `X-Scrolls: 1` it also says which picture is the first to show a scroll |
| `POST /v1/scroll` with `X-Live: <the view>` | `{"id": 7, "by": 250}`: the phone's own number for it, and pixels, down if positive, up to 2000 | `{"way"}`: `direct`, `relay` or `tailscale`. Scrolls the Mac's active window at once, without the AI. 409 while the Mac works on a request or waits for a yes, while somebody uses it, or once the view was ended there; 503 while it is locked. Never send it twice. 404 from an older Mac |
| `POST /v1/unpair` | | 204, forgets this phone |

`POST /v1/say` may also say which language the recording or text is in: `X-Language: zh` (Mandarin) or `en` (English). Older clients that send `yue` are treated as Mandarin. With `auto` the Mac works it out from what was said or typed. Without it, or with any other value, it is English. State has `"auto": true` if the Mac knows `auto`.

A phone that listens for "Hey Jarvis" by itself first asks with `POST /v1/wake`. The Mac listens to the name again, unless the phone is certain (`X-Certain: 1`), and answers `yes` (go ahead), `mac` (this Mac heard it too and answers itself, so the phone stays quiet), `noName` (it was something else) or `notYou`. With `X-Answers: 1` the phone answers to its name in any case: the Mac then stays quiet, gives up a conversation it has just begun, and never says `mac`. `POST /v1/called` with the same header only tells the Mac so, for a phone that is sure by itself. With `X-Nearly: 1` the phone only suspects its name, so just a greeting with it counts, not a sentence about it. Clients without these headers get the old order, in which the Mac comes first. What is said in the same breath comes to `/v1/say` with the name in it and `X-Name-Ends: <ms>`, where the name ends; the Mac leaves the name out. `bye` means the user is finished. Whoever talks to a locked phone may be anyone. What was said to it without a button, or after a press of a button on its lock screen, is marked `X-Locked: 1` and cannot approve an action.

A phone says with `POST /v1/say` what its app can do. `X-Knows: aside`: it can tell what is said while a request takes long from the reply. State then has `"aside": {"id", "text", "lang", "speech"}` until the reply comes, and the phone reads it once. That is only for requests that were spoken into it, and at once only with `X-Called: 1`, said right after its name or the button: anything later in a conversation may only have been overheard. `X-Knows: countdown`: it shows a step that goes ahead by itself. `confirm` then has `"secondsLeft": 7`, a new state comes each second, and it is not read out. Without `secondsLeft` it waits for a yes, and no answer counts as no. A phone that can't show a countdown, or isn't connected, only ever gets the second kind. `X-Phone-Locked: 1` says that the phone was locked, also after a press of the headphones' button. Then everything takes a yes.

State has `"quiet": {"from": 1380, "to": 540}`, in minutes since midnight, if the user has chosen quiet hours. The phone goes by its own clock, so it also knows when it can't reach the Mac. It makes no sound by itself then, and what the user has just asked for is answered at 30% of the volume. `"unasked": true` marks a reply that comes from a task scheduled earlier: then it is only shown.

**The user's voice through this phone.** For a Mac that listens only to its owner. A voice sounds different through each microphone, so the owner reads sentences aloud here as well.

| Request | Body | Answer |
|---|---|---|
| `GET /v1/settings` with `X-Language: en` or `zh`, and the last `tag` in `If-None-Match` | | The Mac's settings as pages, see below. Without a tag at once; with one as soon as something differs, or 204 after 20 s. An older Mac answers 404 |
| `POST /v1/settings/change` with `X-Request-ID`, `X-Language`, and `X-Phone-Locked: 1` if it is | `{"set": {key: value}}` or `{"do": "task.edit", "on": <id>, "values": {…}, "was": <stamp>}`, with `"owner": true` right after checking who holds the phone, and `"sure": true` after a yes to what it asked | `{"status", "message", "page"}`: `ok`; `refused` and why; `owner` if it takes that check first; `ask` with a question. `page` is what `GET` would say now |
| `POST /v1/audio` with `X-Request-ID`, `X-Offset`, and `X-Preview: 1` in a pause | `audio/x-jarvis-pcm`: the next piece of a recording, while somebody is still talking | 204. The Mac turns it into words early. The only thing it already does then is to open an app or a well-known site that the request clearly begins with, after checking whose voice it is; everything else waits for `POST /v1/say` with the same number. 409 if the pieces don't fit together, 404 from an older Mac |
| `POST /v1/audio/whole` with the same `X-Request-ID`, and `X-Offset: <bytes up to the pause>` | | `{"whole"}`: whether the words so far are a whole sentence. The phone waits 0.6 s after one, 2 s after "open Instagram and then", and 1 s while it doesn't know. 409 if they have gone on; 404 from an older Mac |
| `POST /v1/overheard` with `X-Speech: <id of the reply being read out>`, `X-Sure`, `X-Named` | `audio/x-jarvis-pcm`: what a phone heard while it read out a reply, with its own voice taken out | `{"theirs"}`: whether somebody talks over it, rather than a rest of the reply. `X-Sure: 1` once the phone knows how it sounds in that room; `X-Named: 1` if it thinks it heard its name, and then only that counts. The words are for this only and never acted on; the request comes with `/v1/say` as always. `/v1/say` answers `quiet` if somebody only said "wait" over a reply. 404 from an older Mac |
| `GET /v1/voice` | | `{"status", "isUsed", "mandarin", "isKnown"}`: `ready`, or `macFirst` if the Mac doesn't know the owner's voice itself yet |
| `POST /v1/voice/begin` | `{"owner": true, "mandarin": false}`; `owner` only after checking who holds the phone | `{"status", "id", "lessons", "sentences": [{"text", "size"}]}`. The first `lessons` sentences are to learn from, the others to try it out |
| `POST /v1/voice/sentence` with `X-Training: <id>`, `X-Index: <n>` | `audio/wav` | `{"status": "ok"}`, for the last ones with `now` and `before`: whether the voice was recognized, now and with what was known before. `again` with `why`: `quiet` or `words` |
| `POST /v1/voice/learn` with `X-Training: <id>` | | `ok`; `again` with `which` to read once more; `different` if it may be somebody else's voice, and then nothing is saved. A busy Mac can need a minute for this. A phone that asks again in the meantime gets the answer to the same learning, so nothing counts twice |

The recording counts only for what is said into this phone, together with those made at the Mac, and never for unlocking the Mac.

Next to the Mac, the same sentence can come from the phone and the Mac's own microphone. Whichever is first is done, the other is dropped. For that a phone says how long ago a recording ended, `X-Spoken-Ago: <ms>`, worked out anew for every try, and `X-By-Itself: 1` if it was said in a conversation, without a button. The status `mac` means that it is done already: the phone says nothing and waits for its name again. If the phone was first, state gets `macListens`, a number that rises each time, and the phone goes back to waiting for its name as well. After a press of the button the phone gets the answer even if the Mac was first. Text and recordings without `X-Spoken-Ago` are always done. With text it says how long ago that was sent. A "yes" from before the question came up was the answer to something else, so it approves nothing and gets the status `nothing`.

Completed background jobs that the phone started appear separately from the conversation in the optional `agentAlerts` list. Each item contains `id`, `text`, and `lang`. Wait for `agentAlertsReady` and for local microphone or playback activity to finish. Fetch audio at `GET /v1/speech/<id>`, with text-to-speech on the phone as a fallback. After playback, send `POST /v1/agent-alert/ack` with the alert's ID as `{"id":"..."}`. The server retains unacknowledged alerts for their original phone, up to 24. The same acknowledgement can be retried. A phone that didn't pair with the platform `android` gets the same sentence as a `reply` instead, once the Mac is free.


State is always complete, so a missed event never matters. `seq` only ever rises, and `label` is ready to show ("Ready", "Opening Chrome", "Your Mac is locked"):

```json
{"seq": 12, "phase": "idle|thinking|acting|asking|confirming|paused|error", "label": "Opening Chrome", "heard": "open chrome",
 "lang": "en", "reply": "Chrome is open.", "question": null, "confirm": {"id": "…", "what": "Send this to Sam"}, "speech": "id or null", "away": false}
```

Rules
- The same `X-Request-ID` never runs twice: the first answer is returned again (kept for 10 minutes). Phones retry with the same ID until they get an answer, for up to 2 minutes, then ask the user.
- On an Android phone, the page first offers to hand the code to the app, with `aurafall://pair?host=<host>&code=<code>`. A copy built under another name uses that name in small letters, such as `jarvis://`.
- The pairing link is `https://<host>/#pair=<code>`: 10 letters and digits, valid 5 minutes, once, gone after 5 wrong tries. The Mac keeps only a SHA-256 of each device token.
- For a request from a phone, `confirm_action` waits for a yes from the phone or the Mac, up to 2 minutes, then counts as no. It never goes ahead by itself.
  That holds for everything until the Mac is done with it, also if someone at the Mac asks for something meanwhile. Then the Mac shows the question, and is where to answer it.
  Asking Sentient, pressing return and typing several lines need a yes too when a phone asks for them directly.
  Saying or typing a plain "yes" or "no" answers it too; anything else counts as no and is then done as a new request.
- A phone that sends `X-Parts: 1` with `POST /v1/say` may get `speech` with the first sentences of `reply` while `phase` is still `thinking`. The rest of `reply` follows under the same `speech`, whose parts go on until it is whole.
- Replies to a phone's request are spoken on that phone, not by the Mac. For other phones `reply` and `speech` always change together: get `/v1/speech/<id>` at once (it answers when the sound is ready),
  or if `speech` is null or that fails, read `reply` aloud on the phone. Long replies are only spoken up to about 600 characters. News from a background agent arrives the same way, later.
- `lang` is the language the reply, question or confirmation on show is really written in, `zh`, `yue` or `en`, for the phone's own voice to read it. A phone that doesn't find it assumes `en`.
- A phone that last spoke Chinese gets `label` and the usual errors in Chinese too, and `question`, `reply` and `confirm` as far as Claude keeps to it. Chinese replies are only spoken up to about 200 characters, which takes as long as 600 in English.
  Chinese speech is off on the Mac until **Understand Chinese** is switched on in Settings › Phone; until it is ready, recordings in Chinese get 503.
- In Chinese, yes is 是, 是的, 好, 好的, 可以, 确认, 同意, 继续, 发送 or 批准; no is 不, 不是, 不要, 不行, 不可以, 取消, 算了 or 别发; stop is 停, 停下, 停止 or 停一下. Only as the whole text, apart from punctuation and spaces.
  Clicks and knocks can be heard as 是 or 好, so those two only count when typed; spoken, the answer is `nothing` and the Mac keeps waiting.
- Once the user has left the Mac (away mode, screen black), the Mac ignores voices and says nothing aloud, and nothing goes ahead without a yes. The phone used last is then told
  what comes of what was asked at the Mac, just as if it had asked itself.
- If the Mac listens only to the owner or to people they added, a recording that isn't clearly from one of them gets `notYou`, unless it says "stop", or "no" to a waiting confirmation.
  `like` and `needed` then say in percent how much it sounded like them and how much it has to, and `other` whether it was more like another saved voice. A phone never says that aloud. `leftOut` with an accepted request: part of the recording was taken for somebody else's words.
  With several of them in one recording, `heard` has a line for each turn: `Me: …` for the owner, `Sam: …` for others.
- "Too long" and the like while a confirmation waits is kept for later and answers nothing: the Mac keeps waiting.
- Only the phone that asked sees `heard`, `lang`, `reply`, `question`, `confirm` and `speech`; for other phones they are null, and `phase` says whether the Mac is busy.

**Settings on a phone.** `{"seq", "tag", "pages": [{"id", "title", "detail", "sections": [{"title", "note", "rows": […]}]}]}`; a higher `seq` is newer. The Mac describes the pages, checks every change by its own rules and has the only real settings; a phone draws them and asks. A row has a `type`; leave out those you don't know:
- `toggle`, `choice` (`options`: `value` and `title`), `slider` (`min`, `max`, `step`, `unit`), `time` (minutes since midnight) and `text` (`limit`, `hint`) have a `key`, a `value`, and `enabled`. `info` has only a `title` and `value`, `note` only a `title`, `item` a `title`, `detail`, `badge` and `actions`.
- `button` has one of the `actions`: what to send as `do` (and `on`), a `title`, perhaps a question to `ask` before, and `danger`.
- An action with a `form` opens that one of `forms` instead: a `title`, the text of its `save` button, a `note`, and `fields` like rows, but also `lines` (text over several lines), `number` and `moment` (seconds since 1970). A field with `when` counts only while the others have one of those values: `{"kind": ["time"]}`. Start with the action's `values`, and send them back whole, also those you don't show. Send its `was` along unchanged: if someone changed the same thing at the Mac meanwhile, the answer is `refused` instead of writing over it.
- `owner` means: check with the phone's fingerprint, face or PIN who is holding it. `on` only for switching it on, `always` for every change. The Mac answers `owner` if that is missing.
- What can be changed, and what takes that check, is one list in `PhoneControls.swift`. What it asks first, whose voice counts, unlocking, keys, permissions and paired phones are never on it.

## Rules for the code

- New features live in their own files; touch shared files (`Session`, `Voice`, `Agent`, `App`, `SettingsView`) with as few lines as possible. Each setting page is its own view.
- Everything here is off until the user turns it on.
- `VoiceCheck.shared.verdict(_ samples: [Float]) async -> Verdict` (`.owner`, `.guest`, `.several`, `.unsure`, `.someoneElse`, `.off`), 16 kHz mono, says who is speaking, and its `isObeyed` whether to do it. `OwnWords` does the same for a request that is still being spoken, without what others say meanwhile, also at the same moment.
- `Away.shared.isOn` says whether away mode is on, and `Away.isUserGone()` whether the user has left. Anything that listens, speaks or goes ahead by itself at the Mac has to ask the second.
- Each branch opens a pull request into `main` with its tests green and what was and wasn't checked.

### Face ID authorization

Pairing alone does not grant unlock access. While the Mac is unlocked, the owner compares the first six bytes of the public key’s SHA-256 digest in hex on both screens and approves the key using local Mac authentication. The offer expires after two minutes. Removing the phone, removing Face ID or changing the saved unlock password in Settings revokes the approval.

Jarvis uses a Secure Enclave signing key bound to the current biometric enrollment. Each unlock uses a fresh Face ID check. The Mac issues a random 32-byte challenge to the approved phone and accepts a single P-256 signature over the UTF-8 bytes of `Aurafall/MacUnlock/v1` followed by the decoded challenge, using SHA-256. The challenge expires in 20 seconds. The Mac verifies possession of the approved key. It relies on the iPhone app and iOS to enforce Face ID and does not receive biometric data. The existing Mac unlock service handles the password locally.
