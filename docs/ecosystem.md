# Aurafall everywhere

Talk to your Mac from anywhere: headphones → phone → Mac, and hear what happened.
Work happens on the `ecosystem` branch. `main` stays the released version until this is finished.

## Features

| # | Feature | Branch | Status |
|---|---|---|---|
| 1 | Phone link: the Mac serves a small web app to your own phones, paired by QR code | `eco/phone-link` | in |
| 2 | Android app: headset button, works with the screen off | `eco/android` | in |
| 3 | Away mode: keeps working with the lid closed, locks when someone opens it | `eco/away` | in |
| 4 | Only my voice: ignores requests from other people | `eco/voice-check` | in |
| 5 | Teach it: about 30 examples of what you want reported, and how briefly | `eco/teach` | in |
| 6 | Long conversations cost about half | the Mac app itself | in |
| 7 | Carries on by itself when the internet drops or the network changes, and does nothing twice | 1, 2 and the Mac app itself | in |
| 8 | Shows you where on the Mac's screen: arrows, boxes, circles and a note that goes away once read | the Mac app itself | in |

Not planned: storing the Mac password to unlock it, controlling the phone itself, an iPhone app from the App Store (the web app works there).

## How it fits together

```
headphones ⇄ phone (web app or Android app) ⇄ Tailscale ⇄ `tailscale serve` (HTTPS) ⇄ 127.0.0.1:47615 in Aurafall
```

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
| `POST /v1/say` with `X-Request-ID: <uuid>` | `audio/wav` (16 kHz mono 16-bit, up to 60 s) or `{"text"}` | `{"status", "heard"}`; status is `accepted`, `stopped`, `nothing` (no words) or `notYou` |
| `GET /v1/events` | | Server-Sent Events: `event: state`, data as below; a comment line every 15 s |
| `GET /v1/state` | | the same state once |
| `GET /v1/speech/<id>` | | the spoken reply, `audio/wav` |
| `POST /v1/confirm` | `{"id", "approve"}` | 204; 409 if it is no longer waiting |
| `POST /v1/stop` | | 204 |
| `GET /v1/screen` | | the screen now, `image/jpeg`, password apps hidden |
| `POST /v1/unpair` | | 204, forgets this phone |

State is always complete, so a missed event never matters. `seq` only ever rises, and `label` is ready to show ("Ready", "Opening Chrome", "Your Mac is locked"):

```json
{"seq": 12, "phase": "idle|thinking|acting|asking|confirming|paused|error", "label": "Opening Chrome", "heard": "open chrome",
 "reply": "Chrome is open.", "question": null, "confirm": {"id": "…", "what": "Send this to Sam"}, "speech": "id or null", "away": false}
```

Rules
- The same `X-Request-ID` never runs twice: the first answer is returned again (kept for 10 minutes). Phones retry with the same ID until they get an answer, for up to 2 minutes, then ask the user.
- On an Android phone, the page first offers to hand the code to the app, with `aurafall://pair?host=<host>&code=<code>`.
- The pairing link is `https://<host>/#pair=<code>`: 10 letters and digits, valid 5 minutes, once, gone after 5 wrong tries. The Mac keeps only a SHA-256 of each device token.
- For a request from a phone, `confirm_action` waits for a yes from the phone or the Mac, up to 2 minutes, then counts as no. It never goes ahead by itself.
  Saying or typing a plain "yes" or "no" answers it too; anything else counts as no and is then done as a new request.
- Replies to a phone's request are spoken on that phone, not by the Mac. `reply` and `speech` always change together: get `/v1/speech/<id>` at once (it answers when the sound is ready),
  or if `speech` is null or that fails, read `reply` aloud on the phone. Long replies are only spoken up to about 600 characters. News from a background agent arrives the same way, later.
- Once the user has left the Mac (away mode, screen black), the Mac ignores voices and says nothing aloud, and nothing goes ahead without a yes. The phone used last is then told
  what comes of what was asked at the Mac, just as if it had asked itself.
- With "Only my voice" on, a recording that clearly isn't the owner's gets `notYou`, unless it says "stop".
- Only the phone that asked sees `heard`, `reply`, `question`, `confirm` and `speech`; for other phones they are null, and `phase` says whether the Mac is busy.

## Rules for the code

- New features live in their own files; touch shared files (`Session`, `Voice`, `Agent`, `App`, `SettingsView`) with as few lines as possible. Each setting page is its own view.
- Everything here is off until the user turns it on.
- `VoiceCheck.shared.verdict(_ samples: [Float]) async -> Verdict` (`.owner`, `.someoneElse`, `.tooShort`, `.off`), 16 kHz mono, is the only way to ask who is speaking.
- `Away.shared.isOn` says whether away mode is on, and `Away.isUserGone()` whether the user has left. Anything that listens, speaks or goes ahead by itself at the Mac has to ask the second.
- Each branch opens a pull request into `ecosystem` with its tests green and what was and wasn't checked.
