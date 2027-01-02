# Measuring a change of speaker

The opt-in test in [VoiceBoundaryTests.swift](../Tests/AurafallTests/VoiceBoundaryTests.swift) measures when the streaming speaker filter ends an enrolled speaker's request while a different person continues speaking. It runs locally without a microphone or a model service.

Use the [LibriSpeech test-clean corpus](https://www.openslr.org/12/) by Panayotov et al. (CC BY 4.0). The test uses excerpts, inserting pauses and joining speakers. No audio is included in this repository.

From the repository root, set `corpus` to the extracted test-clean directory and run the following in a shell.

```sh
corpus=/path/to/LibriSpeech/test-clean
work=$(mktemp -d)
mkdir "$work/first" "$work/second" "$work/third"
for id in 1320 2094 260 5639 6930 7729; do
    cp -R "$corpus/$id" "$work/first/"
done
for id in 121 1221 1284 1580 1995 237; do
    cp -R "$corpus/$id" "$work/second/"
done
for id in 3575 3729 4077 4446 7021 7127; do
    cp -R "$corpus/$id" "$work/third/"
done
for group in first second third; do
    AURAFALL_BOUNDARIES="$work/$group" swift test --filter recordedSpeakerBoundaries
done
```

The first four usable clips per reader enroll the voice. Subsequent clips form three transitions per reader, with gaps of 100 ms, 600 ms and zero. A fourth case uses the same reader after a 400 ms pause. Each reader is paired with the next reader in sorted directory order. Enrollment adds randomized fan noise, so repeated results can vary.

The test feeds 400 ms increments and scores the first reported end. Delay is audio time since the second clip starts, excluding computation and transcription time. Missed changes are counted separately from the median. A voiced 20 ms frame counts as retained when its filtered RMS exceeds one third of the original. Frames beyond the detected end count as removed. These measures describe energy retention and timing. They cannot establish word accuracy or identify individual speakers in simultaneous speech.

## Local comparison

The same harness ran against `d7d8744` and the revised code. The first two groups informed the changes. The third group was reserved for the final comparison. Each group has six speakers, 18 speaker changes and six same-speaker continuations. All 54 owner clips were accepted in both runs. Neither run ended a same-speaker continuation early.

| Group | Changes detected, before → after | Median delay, seconds | Owner frames lost | Next speaker's frames retained |
|---|---:|---:|---:|---:|
| First | 15 → 18 | 1.40 → 0.90 | 28 → 0 of 1,399 | 281 → 59 of 1,783 |
| Second | 15 → 17 | 1.40 → 1.00 | 5 → 0 of 1,281 | 394 → 215 of 1,655 |
| Third | 18 → 18 | 1.35 → 0.85 | 23 → 10 of 1,250 | 10 → 18 of 1,711 |
| Combined | 48 → 53 of 54 | 1.40 → 0.90 | 1.42% → 0.25% | 13.30% → 5.67% |

The second group still had one missed change. In the third group, eight more frames of the second speaker survived, even as the first speaker lost fewer frames. These are single runs on concatenated English audiobook clips. The results do not measure live microphone latency, wake detection, overlapping conversations, word error rate, or performance in noisy rooms.

## Interruption playback tests

Run `AURAFALL_E2E=1 swift test --no-parallel --filter e2eTalkingOverAReply` with the local speech model installed. The test mixes a synthesized request with an echo of a reply. It checks that ignored sounds let the entire reply play and that a real request reaches the session once. Stop times are measured in 100 ms steps and include recognition. The speakers and microphone are simulated.

For the optional `recordedInterruptions` test, set `AURAFALL_OVERLAP` to a directory of mono, 16-bit, 16 kHz PCM WAV files. For each of four speakers numbered 0 through 3, include the following files, replacing `N` with the speaker number.

- `N-0.wav` through `N-3.wav` for enrollment, each with about four seconds of clear speech.
- `N-speech0.wav` and `N-speech1.wav` for two different utterances of two to three seconds. Keep these separate from enrollment. The first utterance also tests rejection when a different speaker is enrolled.
- Optional `N-um0.wav` and `N-um1.wav` for isolated hesitations or other sounds that should leave playback alone.

The last test feeds recorded audio through the echo canceller, voice check and transcription. It measures the audio needed for a decision, excluding processing time. It does not send the words as requests. The tests use temporary voice profiles.
