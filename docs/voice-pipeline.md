# How Aurafall hears you on the Mac

The Mac listens for a greeting, follows a request, then either keeps listening or closes the bar. It answers a greeting with “Hi!” and a farewell with “Bye!”. The language model that handles a request does not decide whether you said “Hi Jarvis” or “Bye Jarvis”.

```mermaid
flowchart TD
    Mic["Microphone"] --> Tap["AudioTap • 16 kHz mono"]
    Tap --> Standby["Standby • last phrase"]
    Standby --> Check["Speaker check if enabled"]
    Check --> Wake["Local transcription and wake name"]
    Wake -->|Greeting| Active["Active listening"]
    Active --> Live["Apple speech • live captions"]
    Active --> Own["OwnWords • speaker filtering"]
    Own --> Final["Local transcription at a pause"]
    Live -.->|When no speaker was cut| Decide["Interpret the request"]
    Final --> Decide
    Decide -->|Goodbye| Standby
    Decide -->|Command| Session["Session • local action or AI service"]
    Session --> Reply["Spoken reply"]
    Reply --> Echo["TalkOver • remove playback echo"]
    Echo -->|Interruption| Active
```

## Three different decisions

**When did speech start and stop?** [AudioTap and Voice](../Sources/Aurafall/Voice.swift) track the room level, peaks and pauses. The English recognizer gets an early look after about 100 ms of quiet and a second look after 250 ms. These are observation points. A complete short command, a sentence and an unfinished thought have different waiting times. Recognition and model startup also take time.

The microphone feeds a rolling 16 kHz mono buffer. For 0.9 seconds after the listening chime starts, only sound that the speech detector takes for a voice can start a request, so the app does not answer its own chime. When Aurafall speaks a reply, [TalkOver](../Sources/Aurafall/TalkOver.swift) uses playback timing and echo cancellation to listen for an interruption.

**Whose words count?** In Everyone mode, Aurafall estimates distance from loudness relative to the greeting. A sustained close voice is stronger evidence than a single peak. For a short request followed by quieter conversation, the app tapers the edges of the nearby phrase and reduces quieter sound between syllables. Two people at similar levels are difficult to separate this way.

For a shared room, choose **Settings › My voice › Only me** and record your voice with the microphone you use. [VoiceCheck](../Sources/Aurafall/VoiceCheck.swift) compares a 192-number representation of speech from ReDimNet2+ with saved profiles. [VoiceFilter](../Sources/Aurafall/VoiceFilter.swift) uses VoxLock to extract a recorded speaker from overlapping voices. [OwnWords](../Sources/Aurafall/OwnWords.swift) compares the original, the retained signal and what the filter removed. It looks for speaker changes across pauses and keeps the words of allowed speakers in order. Once it cuts another speaker out, live captions cannot replace the filtered transcript. A stop request can interrupt work even when another person says it. A voice match by itself cannot prove identity.

**How does it learn?** With **Learn from voice requests** enabled, [VoiceAdaptation](../Sources/Aurafall/VoiceAdaptation.swift) uses the existing speaker vectors from accepted owner requests. At least two seconds of voiced frames must remain, without a speaker cut. Each part must score at least 0.35 against manual training and beat each guest by more than 0.12. The combined score must reach 0.50. Each Mac microphone name and paired iPhone ID has a separate running mean. After 32 requests, each new observation contributes 1/32. The Mac keeps the means and counts in a private file alongside the original profiles.

After three qualifying requests, a match up to 0.04 below the usual cutoff may pass if the learned mean clears that cutoff by another 0.10 and no guest is close. These borderline matches cannot train the mean. A similar voice can still pass. Wake checks and voice unlock use the original profiles. Pausing stops both adaptation and use of the learned mean. Forgetting a phone removes its mean. Resetting learning or changing manual enrollment clears all means.

**What was said?** Apple SpeechAnalyzer or SFSpeechRecognizer supplies live text while the bar is listening. [Dictation](../Sources/Aurafall/Dictation.swift) runs Cohere Transcribe 2.0 Nano locally for English. If you turned on Mandarin, [ChineseSpeech](../Sources/Aurafall/ChineseSpeech.swift) reads the same recording with Apple's Mandarin model, also on the Mac, and [LanguageGuess](../Sources/Aurafall/LanguageGuess.swift) picks between the two. [WakeName](../Sources/Aurafall/WakeName.swift) distinguishes a direct farewell from a request such as “write bye Jarvis in the note”. If the recognizer joins a quiet farewell into one word, Aurafall can check the name separately at a dip in volume. That extra check can only dismiss the bar. It cannot execute a command or unlock the Mac. An accepted request can still send text and relevant screen context to the configured AI service.

## Reproduce the checks

Run each command separately on the same Mac with the same voices and model versions. Let the Mac finish other heavy work first. These simulations feed synthesized audio into the microphone pipeline. Room noise varies between runs.

```sh
swift test --no-parallel --filter continualVoice
swift test --filter 'isolation|byeIsOnlyGoodbye|voicesAreToldApartWhileTheyTalkAtOnce'
AURAFALL_E2E=1 swift test --filter e2eWakeByName
AURAFALL_E2E=1 AURAFALL_SOFT_WAKE=1 swift test --filter e2eWakeByName
AURAFALL_E2E=1 swift test --filter e2eOnlyTheOwnerIsObeyed
AURAFALL_E2E=1 swift test --filter e2eOthersInTheRoom
```

Count greetings and dismissals separately. Check the room transcript for extra requests even if both intended commands worked. Measure time from the end of speech, and report missed phrases separately from latency. A synthetic pass rate does not establish accuracy for a particular room, accent or microphone.
