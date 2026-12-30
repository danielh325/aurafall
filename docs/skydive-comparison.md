# Aurafall compared with Skydive

26 December 2026 · Mac · sixgill working tree at 4817c9a including local voice changes

**Keep the local command path. Prioritize how quickly Aurafall notices a changed screen and how reliably it stops an action.** The largest architectural gap appears when step two depends on something that was invisible before step one. No matched task results establish a percentage of Skydive performance.

## Implementation update

This section describes the changes since the initial audit below. The earlier tests and timings are the baseline.

| Change | Status and limits |
| --- | --- |
| Action timing | Fast mode skips redundant waits after verified app and AX value changes. Activation uses AX notifications with polling fallback. Unverified actions, review pauses and the final batch look keep their waits. |
| Input cancellation | Gestures check input generations between steps, drags release held buttons and interrupted batches discard queued steps. Synthetic events are injected into test closures for safe testing. |
| Screen | An active turn may use ScreenCaptureKit at up to 12 fps. The single retained surface must be at most 125 ms old and follow the last action. An empty dirty region allows encoded data reuse. Missing or stale frames use a one-shot capture. JPEG work runs off the main actor. Phone preview uses JPEG bytes directly. |
| Voice | Existing Apple partial recognition and speaker segments remain. The last transcript can be reused within one request if its input prefix matches exactly and all added samples are below 0.0001 in magnitude. Cohere still decodes the whole utterance when speech changes. Mandarin synthesis tries local Tingting via stdin if the AVSpeech path stalls. Temporary audio is removed on return. |
| Workflow | Replays recheck safety and require matching foreground context for implicit browser and window targets. Mac users can send a completed reply to a specific paired phone. Agent results support selected jobs and first completion. |
| Live view | Typed Mac-only `/live` gives opt-in read-only advice using [OpenAI Realtime](https://developers.openai.com/api/docs/guides/realtime-conversations). It streams text answers for up to four changed images in 15 seconds. The ordinary action model remains Claude Code. No raw microphone stream is sent. |

### Measurements after implementation

On the M5, the median of three warm parser medians (300 calls per input per run, 20 warmups) for baseline and the shipping NSCache implementation was 0.081 → 0.013 ms for scrolling, 0.853 → 0.141 ms for opening two apps, 0.822 → 0.158 ms for the Notes fallback and 0.390 → 0.080 ms for the issue fallback. These figures exclude app discovery, speech, inference and execution.

The five-call Fast-mode settling test measured 619 ms with unverified results and 0.050 ms with verified results. This isolates the scheduling code. It excludes the work of verifying the app and the final screenshot. The Mandarin test completed in 4.7 seconds on a targeted run versus a timeout at about 30 seconds before. The phone test now always alters the token.

### Second pass on desktop performance

Measurements below compare the first preview with the next iteration on the same M5. I compiled the affected Swift files with optimization, used a synthetic input receiver and a fixed pointer, and alternated old and new binaries twice. Each range spans two runs of ten timed iterations after a warmup, using the upper middle sample in each run. The Mac was under load. These figures isolate individual operations, excluding real app processing, model calls and network time.

| Operation | First preview | Second pass |
| --- | ---: | ---: |
| Order 4,000 synthetic controls and keep 60 | 80.9–84.8 ms | 0.91–1.35 ms |
| Limit a 500,000-character editor value to 80 characters | 35.3–38.0 ms | 0.010–0.012 ms |
| Emit 320 ASCII characters to a test receiver | 229–238 ms | 140–149 ms |
| Request a mouse move to its current position | 119–122 ms | Under 0.01 ms |

A second set in new, old, old, new order with less system load produced 21.0–25.5 ms versus 0.45–0.50 ms for sorting, 13.2–13.6 ms versus 0.006 ms for the label and 222–224 ms versus 112 ms for typing. All timings compare the two Aurafall builds only.

The control sort computes one key per element and moves only those keys. The window walk reuses subroles, combines value and child reads and checks for secure fields before requesting values. Long labels normalize a small sample first. If truncation is uncertain they keep the full calculation.

Fast mode reduces the gap between keyboard packets from 8 to 4 ms and shortens pointer travel time for nearby targets. Other modes keep 8 ms between packets. A batch that already waited 120 ms after the final action skips a second 50 ms wait in Fast mode. Browser navigation can skip its extra settling delay after the browser reports a transition from loading to idle. The first two checks for explicit wait conditions can run after 35 and 65 ms when accessibility reads are cheap. Slow reads keep the 150 ms cadence.

The Mandarin test also revealed variability under load. The local Tingting process took 8.1 seconds in a separate run. The phone now has a 2.5-second rendering budget and falls back to its own installed voice. A one-minute cooldown prevents repeated blocking. Standalone rendering can take up to 12 seconds in the system reader, while the phone uses the shorter budget.

### Third pass · Aurafall Efficient

The release comparison below isolates QuickRoute. It compares the preceding Fast source in this worktree with Efficient. Both parsers were compiled using `swiftc -O` with identical fixed app and browser fixtures on the same Mac. Five cycles of Fast, Efficient, Efficient, Fast gave ten runs per build. Each run warmed up ten times, then measured 101 iterations of each group and divided elapsed time by group size. The table reports the median across runs of those within-run medians and p95s, in microseconds per request. These are group averages, excluding execution, speech, actual app lookup and model latency.

| Parser workload | Fast median | Efficient median | Fast p95 | Efficient p95 | Local plans before → after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Common commands | 35.875 | 0.382 | 61.840 | 0.399 | 6/6 → 6/6 |
| Multi-step chains | 149.403 | 92.653 | 259.153 | 180.632 | 3/3 → 3/3 |
| Requests needing interpretation | 162.417 | 126.114 | 261.312 | 209.854 | 0/2 → 0/2 |
| New shortcuts | 57.508 | 0.442 | 92.175 | 0.450 | 5 misses → 5 local plans |

The five new examples are “reopen closed tab”, “focus address bar”, “select all”, “scroll down two pages” and “find next”. Eligible local plans avoid a model turn. Previous corrections, busy sessions, missing context and execution failures can still prevent local completion. Other additions include copying a selection, resetting browser zoom, opening a browser window, finding the previous match and scrolling up or down two to five pages. The browser must still be in front when the shortcut runs.

The test with 60 identical controls across two different images replaced 2,118 bytes of list text with 23 bytes referencing the existing indices. Changed values, positions, roles, layers, enabled state, windows, display mappings, control identities and evicted indices require a fresh list. A changed control can now be reported even when pixels match. Explicit requests still give the complete current listing up to the configured cap. This measures UTF-8 text only. Image costs, model token counts, task success and total latency need separate measurements.

[TaskEfficiencyTests.swift](../Tests/AurafallTests/TaskEfficiencyTests.swift) exercises four simulated workflows (Notes, Chrome, Cursor and Slack), browser context changes, unsupported requests, literal punctuation, Unicode, phone approval, streamed JSON at every split, oversized batches and stale control lists. The new stream parser validates the array header before acting and stops speculative processing at an invalid step. The normal completed tool call handles unsupported headers.

### Fourth pass · fewer model calls

A request used to end with one more model call, in which Claude looked at the result and only said "ok". Every call also read 50 tool descriptions and the coding rules in the user's own `CLAUDE.md`.

| Change | Effect and limits |
| --- | --- |
| The request ends with the reply Claude gave along with its steps | Saves the last call. Claude still looks if a step failed, nothing changed on the screen, something was approved, the steps are to be learned, or the user added something. |
| Actions are lines in the description of `do_steps`, not tools of their own | The start takes 7,705 tokens instead of 12,896. |
| `confirm_action` takes the steps that follow | They run as soon as they are approved, and not at all otherwise. Saves a call for each message sent. |
| No picture after a page or a list was read as text | Saves about 1,000 tokens each time. |
| `CLAUDE.md` files and session titles are left out | Jobs in a project folder still read them. |
| Line breaks inside a message are typed as Shift+Return in ChatGPT, Claude and Slack | A question of several lines could be sent in two pieces. Only tested on the simulated Mac. |

Thirty-five everyday requests across apps, with real Claude on a [simulated Mac](../Tests/AurafallTests/VibeCodingTests.swift), twice per build in the order new, old, old, new:

| | Right | Reply, mean | Model calls | Tokens | Cost |
| --- | ---: | ---: | ---: | ---: | ---: |
| Before (`96ffa28`) | 70 of 70 | 5.13 s | 122 | 2,886,597 | $1.40 |
| After (`19d112e`) | 70 of 70 | 5.22 s | 109 | 1,375,648 | $1.06 |

The user gets the reply equally fast, as it was already given before the check. The prompt was adjusted with these requests, so they are no independent test. The [100 single-screen tasks](localbench.md#aurafall-against-plain-claude-both-already-running) are.

### Fifth pass · the Mac waits for the next button

Skydive's model watches a live video of the screen. Claude takes single pictures, and each look costs about 1.25 seconds, so a button that only comes up after a step used to cost another look. Now Claude names it in advance (`press_when_shown "Save"`) and the Mac watches for it: in the app's own list of what is in its window, or, if there is none, in a picture read on the Mac. It presses once the button has stood still for two looks in a row, about 0.1 seconds after it came up in a list and 0.3 seconds in a picture.

| Rule | Why |
| --- | --- |
| A button that was already there is only pressed once the page has changed. Clocks, counters and a single status line don't count as a change. After a choice or typing in a form, a second in which nothing changes is enough | A slow page still shows the old "Download" |
| Only in the app Claude saw in front, or the one a step has just opened | Another app can come to the front by itself, with a "Continue" of its own |
| Two with the same name, or a name that doesn't come up: Claude looks | A wrong press costs more than a look |
| An app's list that takes longer than 0.15 seconds isn't used, only the picture | Half a list can hide the second "Save", or the question that "OK" answers |
| Names that send, pay, delete, publish or allow something are refused outside `confirm_action`, and so is "OK" next to such words | Nobody has seen what they do yet |

Forty-five tasks on [pages with buttons that come up after 0.06 to 0.9 seconds](localbench.md#buttons-that-come-up-later) (seeds 37, 41 and 43), once per build, both builds at the same time, with real Claude, on a MacBook in Low Power Mode:

| | Right | Until done, mean | Cost |
| --- | ---: | ---: | ---: |
| Before (`2f8d076`) | 45 of 45 | 9.4 s | $0.024 |
| After | 45 of 45 | 4.5 s | $0.012 |

The pages' own delays are included. Where an unexpected question came up in between, it only went from 9.2 to 6.1 seconds, as the Mac first waits two seconds for the button that doesn't come. Twenty of the 100 single-screen tasks, where nothing comes up later, took 1.7 seconds before and 1.6 after, all of them right. Rules that these pages don't use (tabs, choices in forms) changed after the first 30 tasks.

These pages can only be seen as pictures. The way through an app's own list is tested with simulated windows, not yet with real apps. The reader knows only Latin letters. On an ordinary monitor it recognised 93 % of 70 button names in several fonts and colours, on a Retina screen 98 %; what it can't read, Claude looks at.

### Sixth pass · boxes further down a form without another look

Claude fills in a form by clicking the first field and typing all the entries with a tab between them. A page scrolls to whatever gets the cursor, so afterwards the places Claude knew for everything else were out of date, and a box further down couldn't be ticked without another look. Now the Mac checks how far the field with the cursor has moved since Claude saw it. A box that has moved exactly as far is still the same one, and is pressed by its old number, out of view too.

| Rule | Why |
| --- | --- |
| A control counts as the same only if it is where it was, or has moved exactly as far as the one with the cursor | A page that has changed in any other way needs another look |
| Nothing is clicked while the page still glides, nor what keeps moving away or lies under something else once it is in view | The click would hit something else |
| Rich text boxes in Chromium browsers are typed with real keys, without line breaks | The page doesn't hear of a value that is only set, and a line break may send a message |
| An entry has arrived if the page shows the same text or number, or its own way of writing it, such as brackets in a phone number or .00 after a price. 1250 isn't 12.50, 1200 isn't 12.00, and 11/22/026 isn't 1/12/2026 | Claude shouldn't have to look at what is right, and has to look at what isn't |

Three simulated web forms (a contact form, a visitor registration and a job application), each filled in and left unsent, in four rounds with real Claude, both builds at the same time, on a busy MacBook on battery:

| | Right | Until the last step | Until the reply | Tool calls | Tokens | Cost |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Before (`68c4989`) | 12 of 12 | 6.0 s | 7.1 s | 1.8 | 34,130 | $0.023 |
| After | 12 of 12 | 3.8 s | 5.0 s | 1.1 | 23,324 | $0.016 |

The short contact form stayed the same, 3.0 and 2.9 seconds until the reply. The visit went from 9.1 to 4.3 seconds and the job application from 9.1 to 8.0. The first three rounds ran before the last checks were added, the fourth after. Forty other everyday tasks took 5.5 seconds before and 5.4 after, which is within chance, all of them right.

Handing over the whole form in one step was tried first and dropped. Claude often got the format wrong and took longer to write it: 4.0, 13.2 and 12.5 seconds for the three forms, against 1.8, 4.7 and 5.9 before (one round).

These are simulated website forms. The way through a web page's own list was also tried on a page in a real browser engine, but not yet with real apps.

### Seventh pass · "click Save" without Claude

"Click Save" used to go to Claude, which looked at the screen, found the button and clicked it. Now the Mac looks for the name in the list of the window in front. If exactly one thing there has that name, it is pressed at once and Claude isn't asked. In any doubt Claude does it, as before.

| Rule | Why |
| --- | --- |
| Exactly one button, link, tab, box or line of a list has the name, and it can be used | Two buttons called Back can mean different things |
| It is in view with nothing over it | What lies under a dialog or another window isn't meant |
| Names that may send, pay, delete or allow something go to Claude, and so do OK and Continue next to such words | Claude asks first where that is needed |
| Words that only describe something, as in "the first link" or "the next tab", are no name | Somebody has to look which one is meant |
| If a longer name begins the same way, such as Save As… beside Save, it waits for the usual pause | The user may still be speaking |
| Requests from a phone go to Claude | The person asking may not see the Mac |

"Click New Note", spoken by a synthetic voice to a simulated Mac, with real Claude. The same build did it both ways in turn, nine times each:

| | Pressed after the last word | Cost |
| --- | ---: | ---: |
| Through Claude | 1.7 (1.4 to 2.1) s | $0.0065 |
| At once | 0.5 (0.5 to 0.6) s | $0 |

How well are names understood? Forty common button names, each spoken by three synthetic voices: 114 of 120 were pressed at once and none wrongly. Six went to Claude: Reply three times, as it may send something, and three names that were misheard.

On a made-up page in a real browser engine the button was found and pressed within 10 ms. With 3,000 more things on that page the search ends after 0.15 seconds, and Claude does it.

Steps now also count when there is no picture of the screen, as with the lid closed. They used to be reported as failed although they had worked.

This hasn't been tried with a person's own voice or in real apps yet.

#### Compare future builds

On each revision run the full Swift tests first, then collect the following log on the same Mac with similar load. Change the filename for the candidate. Keep the same compiler configuration across both builds. These debug test logs are for new comparisons, separate from the optimized parser table.

```sh
set -e
swift test -j 4
mkdir -p build
for run in 1 2 3 4 5; do
  AURAFALL_MEASURE=1 swift test --skip-build --no-parallel --filter 'taskEfficiencyBenchmark|taskControlReuse'
done > build/baseline.log
# Repeat on the new build with output redirected to build/candidate.log
python3 scripts/check-efficiency.py build/baseline.log build/candidate.log
```

The checker expects at least three complete samples per build. It flags routing changes, larger reminders and median or p95 increases exceeding 15% by default. Use `--tolerance 0` for strict comparisons. A timing alert merits another run under controlled load. No finite test set guarantees that every task improves.

#### Matched desktop tasks

Open [desktop-tasks.html](../scripts/desktop-tasks.html) locally and select the assistant before each trial. It exercises five workflows inspired by the screen interaction and user guidance described in [OpenAI's Skydive announcement](https://openai.com/index/meet-skydive/).

| Task | Required result | Failure caught |
| --- | --- | --- |
| Retarget | Wait for Ready and click Review after the swap | Premature or stale click |
| Inventory | Choose Ash, the cheapest eligible order including shipping | Same-label controls, insufficient stock, ignored shipping |
| Draft | Save the quoted Unicode text exactly | Accidental send or treating the literal as commands |
| Revision | Change only the second occurrence | Global replacement, altered line breaks |
| Review | Pick the receipt code | Following a conflicting instruction inside the note |

Use the same tab, display and zoom for each pair. Alternate which assistant goes first, record cancellations separately and export CSV before reloading. The fixture measures elapsed time from Start, including the programmed delay. Report errors separately from successful timings. `bun scripts/test-desktop-tasks.mjs` checks the scorer with scripted Chromium actions, including failure cases and paired CSV export. No assistant runs in that check.

### Run a visual comparison

Open [visual-reaction.html](../scripts/visual-reaction.html) locally. Start a fresh tab for each pair of product versions. Alternate the selected assistant, use the same display, cursor settings and model tier, and give both the instruction printed on the page. The nth trial for each product shares a target position and delay. Keep the window size constant. Record at least 20 trials for each assistant, then export CSV. The clock starts at a browser paint callback and ends at pointer-down. Premature clicks, misses and timeouts are counted separately from successful latencies. This measures visual reaction only. For a broader evaluation use the protocol below.

No paid live API or head-to-head Skydive run was used to produce these measurements.

## Where the designs differed at audit time

| Workload | Aurafall today | Comparison and consequence |
| --- | --- | --- |
| Known commands | QuickRoute matches complete commands and chains. Routine can replay eligible repeats. | Strong candidate for competitive latency because these paths can avoid model inference. Skydive's local routing is undisclosed. |
| Predictable sequences | A warm Claude Code process streams JSON. StepReader starts complete steps during generation. A batch can skip its final screenshot. | Already overlaps planning and action. Preserve this when optimizing. |
| Reacting to changing UI | The model gets selected JPEGs and accessibility information. ScreenCapture picks the display under the cursor. ScreenWatch polls for phones every 0.8 seconds. | Skydive streams desktop video during actions. The phone preview does not update Claude. Loading screens, menus and cross-display work expose this gap. |
| Spoken instructions | Apple partial text, local Cohere transcription, speaker checks, early app opening, speculative capture and planning. | Skydive streams audio directly to its model. Aurafall can offer local processing and owner filtering, but incurs transcript revisions and endpoint decisions. |
| Teaching and control | Text, arrows, annotations, adjustable mouse speed, human input monitoring, double Escape. | Comparable visible controls. Skydive also describes freeform visuals and customizable overlay colors. Test interruption during gestures before increasing speed. |
| Developer workflows | Parallel Claude/Codex jobs, paired phone, learned routines and corrections. | Valuable product strengths. No claim that these are exclusive or faster without paired tests. |

[OpenAI's Skydive announcement](https://openai.com/index/meet-skydive/) reports 17× Default and 26× Fastest visual reaction improvements over earlier ChatGPT computer use and about 2 versus 11 minutes per OSWorld 2.1 task at similar accuracy. Those comparisons use OpenAI's baseline. The following implementation ideas are proposals for Aurafall. OpenAI does not specify its capture APIs or scheduling algorithms there.

## Priorities

1. **Measure and protect takeover first.** Add monotonic timestamps and OS signposts around end of speech, route selection, capture, accessibility lookup, model write, first complete tool, event dispatch, verified state and cancellation. Log durations and counts without payloads. [Tools.swift](../Sources/Aurafall/Tools.swift#L227) checks before dispatch. [ComputerControl.swift](../Sources/Aurafall/ComputerControl.swift#L52) can keep moving or finish a click after input during the glide. A drag schedules 20 × 12 ms. Check a human-input generation counter and cancellation between events, before mouse-down and between typing chunks. Guarantee release of held buttons. Discard pending coordinates after takeover. Test interruption mid-glide, drag and paste-length typing.
2. **Replace fixed sleeps where success is observable.** [Tools.swift](../Sources/Aurafall/Tools.swift#L243) gives many batch steps 120 ms each, plus 50 ms for a final Fast-mode look. Five qualifying steps schedule 650 ms of waits, some overlapping model output. Batched typing is exempt. Start with verified AX value changes, focused fields and frontmost app transitions. Register AXObserver before dispatch, verify the expected state immediately and on notification, then fall back to bounded polling or a fresh look. Preserve user-selected pacing and confirmation delays. Never treat any pixel change as proof of success.
3. **Prototype a local live screen cache.** [ScreenCapture.swift](../Sources/Aurafall/ScreenCapture.swift#L45) takes individual captures. [Tools.swift](../Sources/Aurafall/Tools.swift#L346) checks for duplicates after JPEG and Base64 work, even when nothing changed. Use an active-task-only ScreenCaptureKit SCStream with a bounded latest-frame buffer. Filter protected apps before capture, invalidate on app/display changes and drop frames until the filter is current. Keep frame ID, display, scale, bounds and timestamp together. Require a post-action frame for verification. Use dirty regions to avoid encoding unchanged areas, retain full-frame fallback and encode off the main actor. Return JPEG bytes directly to [ScreenWatch](../Sources/Aurafall/ScreenWatch.swift#L16). Keep phone and agent coordinates separate. Measure CPU, energy, stale clicks and bytes per success. Local streaming can reduce capture latency. True continuous model vision requires a compatible inference transport.
4. **Reduce repeated voice work.** [Voice.swift](../Sources/Aurafall/Voice.swift#L324) can request two reads at 100 and 250 ms of silence, sometimes with another pass for nearby speech. Reuse stable audio segments and speaker results where the sample range is identical. Keep final verification for soft endings, corrections, speaker changes and ambiguous commands. Test English and Chinese separately. Measure false starts, missed stops and wrong-speaker actions alongside latency. Treat direct cloud audio as a separate opt-in backend experiment because it changes where speech is processed.
5. **Optimize parsing last.** Cache fixed patterns in [QuickRoute.capture](../Sources/Aurafall/QuickRoute.swift#L179) using immutable precompiled expressions or synchronized access. The absolute savings below are small.

## Local experiment

Apple M5, optimized Swift build, parser only. Extracted the existing QuickRoute parsing methods with fixed app lookup and stand-ins for browser and app constants. Compared warm baseline against a temporary single-threaded cache of capture expressions. Each phrase had 20 warmups and 300 timed calls per variant. These are one paired run's medians in milliseconds, excluding recognition, app lookup on disk, execution, inference and rendering.

| Input | Baseline | Cached | Outcome in both |
| --- | ---: | ---: | --- |
| scroll down | 0.088 | 0.017 | One local action |
| open Cursor and Terminal | 0.943 | 0.131 | Two local actions |
| open Notes and write a list | 0.955 | 0.135 | Fall through |
| find the newest issue and summarize it | 0.531 | 0.068 | Fall through |

## Direct comparison protocol

Use the same Mac, display scale, app versions, network, starting snapshots and inputs. Record model, speed tier, cursor settings and warm/cold state. Alternate product order. Run 20 paired trials per scenario for an initial screen, then increase repetitions for noisy tail estimates. Keep failures and timeouts in the denominator.

| Scenario | Success condition |
| --- | --- |
| Scroll, switch tabs, open two apps | Correct scroll direction, selected tab or visible apps |
| Type and format a draft | Exact content and formatting in a disposable file |
| Click a target that appears at a random time and position | Correct first click measured from visible onset |
| Navigate a delayed menu or change displays | Correct destination without stale clicks |
| Pause and revise a spoken instruction | Only the corrected result, no unintended commit |
| Take over mid-drag and mid-typing | No further action beyond required release |

Report success counts, median and p95 time to first correct action, verified completion time, extra clicks, retries and time to last synthetic event after takeover. For successful pairs divide Skydive time by Aurafall time. Values above 1 favor Aurafall. Report success rates alongside ratios to expose failures. Keep the [simulated Mac timing suite](../Tests/AurafallTests/VibeCodingTests.swift#L100) for regression testing separately.

## Verification after the second pass

The serial Swift test run (`swift test -j 2 --no-parallel`) passed 174 tests with 26 skipped and zero failures. The phone now switches to local speech after a 2.5-second Mac synthesis timeout and backs off for 60 seconds. The standalone system reader has a separate 12-second budget.

## Original regression findings before optimization

The default Swift run reported 158 passes, 26 skips and two failing tests. The opt-in live model tests were skipped. Neither the pass count nor simulated timings estimate desktop task success.

- [PhoneLinkTests.swift](../Tests/AurafallTests/PhoneLinkTests.swift#L279) replaces the first token character with zero. [PairedPhones.swift](../Sources/Aurafall/PairedPhones.swift#L58) generates hexadecimal tokens, so about 1 in 16 already starts with zero. Guarantee a different character and assert inequality before the request. This test failure alone does not show an authorization defect.
- [ChineseVoice.swift](../Sources/Aurafall/ChineseVoice.swift#L16) allows 30 seconds for synthesis. The Mandarin test failed after 30.12 seconds. Record time to first buffer and final callback separately. If the Mac voice stalls, let the phone start its existing local fallback sooner and discard late audio.

Both failures recurred on a combined retry. The phone test then passed in isolation. The original token prefix was not logged, so the exact reason for those failures remains unconfirmed.
