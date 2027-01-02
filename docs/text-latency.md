# Measuring text latency on macOS

Run the same release build configuration and the same audio on both revisions. The baseline needs the replay test added to the end of FormTests.swift and its AVFoundation import. Use the same Mac with the speech model downloaded, Fast action speed, and no other builds running. The replay uses an offscreen WKWebView. It sends no keys to the frontmost app and makes no agent requests.

```sh
say -v Samantha --file-format=WAVE --data-format=LEI16@16000 -o /tmp/af-speed.wav \
  'Type exactly the meeting is at three and we will bring coffee.'
AURAFALL_SPEED_AUDIO=/tmp/af-speed.wav swift test -c release -Xswiftc -enable-testing -j 5 --filter textLatencyReplay
```

Each result is in milliseconds. Use the median per workload.

- **Process** measures name correction and local command parsing. Each of five samples averages 20 calls.
- **Insert** measures five verified insertions per length. The fixture allows 25 ms per field observation. It passes generated key events directly to WebKit and checks the final string, including punctuation.
- **Ready** starts at simulated end of speech, runs the two recognition passes with the app's quiet-time thresholds and checks when routing can proceed. A low noise floor keeps both passes active. **Verified** includes typing and a final read of the field when the request can run locally. A request requiring the agent stops at ready. Cloud work can overlap the pause. There are seven trials.
- **Revision** measures another pass over about 40 seconds of speech after adding 150 ms of audio. Each of three trials starts with a fresh utterance. The test also decodes the revised clip without reuse and checks the result independently of the timer.

The model is warm. Microphone capture, live speaker identification, network time, the operating system's event queue and drawing the final frame are outside these measurements.
