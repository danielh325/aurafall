# Local desktop benchmark

Run eight short synthetic tasks in an isolated headless Chromium workspace on a Mac. No VM, gated datasets, microphone, or personal documents are required. The model sees screenshots and the task instruction. Playwright sends its actions to a fresh browser context per trial with networking disabled. The model clients themselves need internet access and send simulated screenshots and text to the selected provider. Live runs consume provider quota and may incur charges.

## Run

This uses the existing Swift guest bridge and Python environment. On a fresh checkout run `scripts/osworld/setup.sh` and `.build/benchmark/osworld/.venv/bin/python -m playwright install chromium` once. The Mac launcher can also reuse an existing Playwright headless shell. Set `LOCALBENCH_CHROMIUM` for a specific executable. After changing Swift code, rebuild the bridge with `swift test --filter osworldGuestBridge`. The test is gated and only executes when a worker supplies its frame directory.

From the project root, run these checks without model calls.

```sh
scripts/localbench/run
.build/benchmark/osworld/.venv/bin/python -m pytest -q scripts/localbench
```

For a live comparison, sign in to Claude Code, choose an unused output folder and run the following.

```sh
scripts/localbench/run --agents aurafall:sonnet claude:sonnet --seed 17 --steps 8 --out build/local-pair
open build/local-pair/report.html
```

To limit usage, add `--tasks research files`. Try another seed to change the supplier order, code and invoice numbers. Other adapters include `aurafall:opus`, `claude:opus`, `openai:MODEL_ID` and `anthropic:MODEL_ID`. The last two require the corresponding API key and a vision-capable model. Keep credentials out of the command line. Compare only trials using the same task list, fixture, screen, step limit and seed.

## Interpret results

Each trial starts at 1024 × 680. Scrolling moves a page by 40 pixels a line, as in Safari and Chrome. Runs with `adapter` 2 or lower in `config.json` moved it by only 1, so tasks that scroll can't be compared with newer ones. The first committed choice or save is final. The evaluator checks the resulting event and exact saved text, even when the agent uses its final step to finish the task. Saying “done” without completing the task earns zero. One step is one adapter prediction, including waits, questions and completion. The guest adapter can internally retry malformed actions. A confirmation request receives a fixed refusal. Runtime errors stop the comparison after that task. The report refuses incomplete pairs.

The eight tasks cover offer comparison, document revision, an order total, file selection, a Mail-to-Notes transfer, an upgrade popup, exact dictation and cancellation. They use browser simulations. Voice cases present text, and the interruption appears after a click. They measure neither speech recognition nor real-time interruption latency. The file and transfer scenarios never operate on native apps. Scores do not transfer to OSWorld or any public leaderboard.

The Aurafall planner stays active for a whole task. The Claude reference runs a tool-free CLI invocation per decision with the last few actions and one image. The API adapters use their own client libraries. Aurafall and `claude-warm` stay open in daily use, so their clock starts at the request, once they are ready. For the others wall times include model, network and process overhead. Runs from before this change timed the start of Aurafall too (`config.json` has no `start` then) and cannot be combined with newer ones. They compare complete setups and cannot isolate model speed. Token totals cover only mutually reported tasks, can include cached input and depend on provider conventions. Unfinished Aurafall trials have unknown token usage. Use multiple seeds and repeat runs before drawing performance conclusions.

`config.json` records the conditions and fixture hash. `results.json` records outcomes, timing, reported tokens, cost and action traces. `solved` is the time until the task was right, `seconds` until the assistant had finished, `startup` the tokens of its start, which `tokens` and `cost` leave out. Regenerate the standalone HTML with `python3 scripts/localbench/report.py build/local-pair`. Review generated text before sharing.

### Check the effect of memory

The default Claude reference has access to action history and the current screenshot. Its prior screenshots disappear when it switches views. The optional `claude-notes` variant explicitly prompts the model to include a short note with each action. The next request sees this note in the same action history. This changes the prompt, so record these trials separately.

```sh
scripts/localbench/run --agents aurafall:sonnet claude-notes:sonnet claude-notes:opus --tasks handoff --steps 8 --out build/local-memory
```

### First local run

The Mac pilot used the Aurafall debug bridge from checkout `270e96a`, Claude Code 2.1.358, Chromium 159.0.8154.6, seed 17 and eight steps. Each setup ran once per task. Aurafall requested the Sonnet alias. The reference reported Claude Sonnet 5.6.

| Setup | Correct final states | Total seconds | Steps | Tokens on seven matched tasks |
|---|---:|---:|---:|---:|
| Aurafall with Sonnet | 8/8 | 56.05 | 34 | 263,405 |
| Standalone Sonnet | 7/8 | 156.35 | 36 | 407,644 |

Aurafall saved the correct code in the transfer task and reached the step cap before returning done. Its token count was unavailable for that task. The standalone reference switched between Mail and Notes repeatedly without saving. In the separate transfer-only trial, both Sonnet 5.6 and Opus 5.6 succeeded in six steps when prompted to retain a note, and Aurafall again saved the code within eight steps. The two runs overlapped briefly, and the second Aurafall process waited for SwiftPM. Treat all timings as observations of these configurations under local load.

## Buttons that come up later

`scripts/localbench/run --later --seed 17` has 15 tasks in which each button only comes up 0.06 to 0.9 seconds after the one before it: a download, an export and a setup of four pages, plus two traps, an unexpected question in between and an older page with the same button. Without `--agents` it checks that every page can be solved the right way and only that way. Give Aurafall enough steps for a live run, since every look at the screen counts as one (`--steps 300`).

## The randomized 100-task suite

`scripts/localbench/run --hundred --seed 17` exercises the scorer offline with a correct, wrong and untouched state for each case. The seed fixes ten variants each of offers, document editing, invoice math, file choice, code transfer, popups, dictation, interruption, calendars and inventory. These are repeated variations on ten templates. They do not represent 100 independent desktop skills.

The live commands below consume account quota. The shell unsets the Anthropic API key for these signed-in CLI runs. Start with one task such as `--tasks files-10` to estimate usage. Keep the same seed, build, adapter, model versions and limit for each agent.

```sh
env -u ANTHROPIC_API_KEY scripts/localbench/run --hundred --steps 10 --agents aurafall:sonnet --out build/test-aura
env -u ANTHROPIC_API_KEY scripts/localbench/run --hundred --steps 10 --agents claude-plan:sonnet --out build/test-sonnet
env -u ANTHROPIC_API_KEY scripts/localbench/run --hundred --steps 10 --agents claude-plan:opus --out build/test-opus
scripts/localbench/run --hundred --steps 10 --agents codex:gpt-6.3-astra --out build/test-gpt
python3 scripts/localbench/compare.py build/test-{aura,sonnet,opus,gpt} --out build/test-comparison
open build/test-comparison/report.html
```

Repeat a command with `--resume` to retry interrupted rows in its original directory. Completed successes and misses are both retained. The comparison rejects different fixtures, keyboard mappings, task sets, browsers, step budgets, duplicate agents and unfinished runs. The runner does not pin provider aliases or hash Swift binaries. Always start a new folder after changing the model, agent logic or build.

The CLI planners can queue a short plan and retain notes across screenshots. One step consumes one predicted tool or a queued action, including waits and termination. Queued actions use no model call. Aurafall uses a separate Swift process and MCP session for each task. Its guest prompt and tool catalog are restricted to simulator capabilities. The Mac app retains its complete tool list. The references use their own CLI sessions, prompts, reasoning settings and startup costs. Model time and account cost cannot be inferred from the wall clock or cached token totals.

For Gemini, use a single explicit task and one model such as `--agents gemini:gemini-helium-low --tasks stock-04`. The Antigravity CLI reads a temporary screenshot using its file viewer. Each decision can consume a large fraction of weekly quota. Check `agy usage` before launching. No Gemini trials run as part of the offline checks.

On macOS, version 2 translates Linux Ctrl+Left and Ctrl+Right to Option for word navigation. Resuming a version 1 manifest preserves the original mapping. To audit affected traces in a combined 100-case report offline, run the following commands. The replay reuses recorded actions even if a corrected screenshot would have led to a different model choice. It never updates live scores.

```sh
.build/benchmark/osworld/.venv/bin/python scripts/localbench/replay.py build/test-comparison
python3 scripts/localbench/report.py build/test-comparison
```

### Aurafall against plain Claude, both already running

Measured on 27 December 2026 with `19d112e`, one trial per task, five parts side by side, Chromium 159.0.8154.6. "Before" is `96ffa28`. Aurafall ran with the app's own prompt and all its actions (`aurafall-full`). Plain Claude (`claude-warm`) is one open session with a short prompt made for this simulator. It cannot control a Mac.

| 100 tasks, seed 43 | Correct | Task right, median | Finished, median | Total | Cost | Reported tokens | Tokens to start |
|---|---:|---:|---:|---:|---:|---:|---:|
| Aurafall, Sonnet 5.6 | 100 | 1.41 s | 1.92 s | 260 s | $1.05 | 1,656,915 | 7,705 |
| Aurafall before, Sonnet 5.6 | 100 | 1.35 s | 2.31 s | 267 s | $1.43 | 3,428,647 | 12,896 |
| Plain Claude, Sonnet 5.6 | 100 | 1.46 s | 2.50 s | 289 s | $1.19 | 644,752 | 911 |

With seed 17 the same setups finished in a median 2.04, 2.40 and 2.73 seconds, and plain Claude Opus 5.6 in 3.72 seconds for $2.48. All were right 100 times.

- Aurafall saves the call that only says a task is done. The task itself is right a little later than before.
- The slowest tasks got slower. The 95th percentile until finished is 4.97 s, against 4.44 s before and 4.60 s for plain Claude. These are tasks that need a look after every click: `interrupt` takes 4.80 s against 3.29 s before, `handoff` 4.67 s against 4.33 s.
- Most of Aurafall's tokens are read from Claude's cache, which costs little. That is why it reports more tokens than plain Claude and still costs less per task.
- Up to $0.013 of the cost of plain Claude is Claude Code naming the session with Haiku, which Aurafall turns off.
- The start is not in the cost. With nothing cached it is about $0.03 for Aurafall and under $0.01 for plain Claude, so Aurafall only becomes the cheaper one after about 20 of these tasks.
- Repeating the same tasks within an hour finds their screenshots in the cache and makes a run look cheaper. Take a new seed to compare costs.

```sh
env -u ANTHROPIC_API_KEY scripts/localbench/run --hundred --seed 43 --steps 10 --agents aurafall-full:sonnet --out build/ready-aura
env -u ANTHROPIC_API_KEY scripts/localbench/run --hundred --seed 43 --steps 10 --agents claude-warm:sonnet --out build/ready-plain
python3 scripts/localbench/compare.py build/ready-{aura,plain} --out build/ready-comparison
```

Set `AURAFALL_TEST_RUNNER` to a command that runs the tests of another build, such as an optimized or an older one, to measure that instead.

### First 100-task comparison

This run started every assistant from cold for each task, which counted against Aurafall.

The first 100-case run used the compact simulator prompt and 11 guest tools for Aurafall with the Sonnet alias. The installed Mac app uses its regular system prompt and all tools. The shorter configuration removes instructions about capabilities that do not exist inside the simulated guest. Use `--agents aurafall:sonnet aurafall-full:sonnet` to compare the two prompts and catalogs in the same simulator. Both stay inside the guest. The regular OSWorld bridge retains the full configuration by default.

These measurements used the benchmark changes in `ef4393e` based on `270e96a` before merging later voice changes. One trial per setup and task, seed 17, 10 steps, Chromium 159.0.8154.6. Interrupted trials without results were resumed. Comparison uses the original keyboard mapping throughout.

| Setup | Correct | Median seconds | Total seconds | Reported tokens |
|---|---:|---:|---:|---:|
| Claude Sonnet 5.6 CLI planner | 100 | 4.12 | 489.62 | 482,773 |
| Claude Opus 5.6 CLI planner | 100 | 4.64 | 548.15 | 480,352 |
| Aurafall with Sonnet, compact guest | 97 | 5.28 | 628.29 | 2,438,787 |
| GPT-6.3 Astra via Codex | 97 | 8.91 | 980.14 | 3,170,766 |

The same three edits failed for both Aurafall and GPT. Chromium on macOS selected a full line instead of a word. Replaying the six affected traces with corrected key handling recovered all six. A fresh live run of all ten document tasks with the corrected adapter scored 10/10 for both. These results do not replace the first live scores. Gemini Helium and Hydrogen each completed just one full inventory trial. A separate single-request file choice succeeded for Helium and failed for Hydrogen. Neither sample is large enough to rank.

Across the original eight pilot tasks, the compact guest run passed 8/8 in 49.67 seconds versus 56.05 previously. Median time increased from 5.84 to 6.11 seconds. The seven tasks reporting tokens in both runs used 158,939 versus 263,405 tokens. The earlier reference used a different prompt and did not support queued plans. The eight-case result cannot be extrapolated to the full suite. Model aliases, cache state, client startup and concurrent host activity can affect the comparison.

### Compact prompt against the app's regular prompt

After merging `main` at `0f4eedd`, both configurations ran the eight pilot tasks once in the same simulator with the corrected keyboard mapping (seed 17, 10 steps, Sonnet alias).

| Aurafall configuration | Correct | Median seconds | Total seconds | Steps | Reported tokens |
|---|---:|---:|---:|---:|---:|
| Compact prompt, 11 tools | 8/8 | 5.35 | 48.32 | 33 | 212,356 |
| Regular app prompt, all tools | 8/8 | 5.20 | 49.36 | 35 | 398,147 |

The compact configuration reported 47% fewer tokens. Accuracy matched and the time difference is within what one trial can show. This does not make the 100-task score a score for the regular configuration, which has only run these eight tasks.
