# Teach

Everything the user teaches ends up as text that goes to their AI. The AI itself isn't changed.

| What | Where it comes from | When it counts |
|---|---|---|
| **Rules** (`TeachRules.swift`) | **Settings › Teach › Rules**: "When …: do …", for how to say things and how to do them | Only with requests they may matter for, up to three of each kind |
| How it reports back (`Teaching.swift`) | 30 short situations, and comments on real replies | Always, as part of the instructions |
| Feedback (`ReactionLog.swift`) | "No, I meant Chrome", see [reactions.md](reactions.md) | Always, as part of the instructions |
| Custom instructions, memory | **Settings › General** | Always, as part of the instructions |

**Which rules go along.** The Mac finds them by their words, without asking an AI: a rule about invoices goes with "find the invoice from May". The most specific comes first, then the newest. What the user says in the request comes before any rule, and a rule before everything else that was taught.

**By voice** (`TeachByVoice.swift`). "From now on, when a task fails, tell me why": the AI calls `save_rule`, asks if it can't tell how far the rule reaches, and the user hears the whole rule before saying yes. If there is a similar one, the AI has to say whether it changes that or comes on top.

**Two that say the same** (`TeachMerge.swift`) become one: the one that counts more often, or else the newer one. That goes by comparing words on this Mac, and only when it is certain. It is shown and can be undone, and then the two stay apart. Two that contradict each other are shown for the user to decide. Paused rules are left alone.

**Try it…** (`TeachTryOut.swift`) lets the AI tell the same outcome twice, without and with the rules, or shows which rules would go along with a request. Nothing is carried out.

**Open tabs** (`TabReuse.swift`). A rule like "When I ask for my Instagram DMs: use the tab that's open" is followed by the app itself, for every way a page gets opened. Without such a rule nothing is looked at and pages open as always.

| | |
|---|---|
| "Open … in a new tab" in the request | A new tab, whatever the rule says |
| A tab of that page is open | It goes there |
| Another page of that site is open | It goes there only if the rule names the site; else a new tab, as the other page may still be needed |
| Several fit, in different windows | It asks which one, as they may be two accounts |
| The tabs can't be read | It says why, and opens a new one only after a yes |
| Two rules disagree | It asks |
| A scheduled task, with nobody there to ask | A new tab |

**What a rule can't do.** It is refused if it is about asking first, confirmations or passwords, also when it comes from a settings file. The AI is told that rules never change when it has to ask.

**From before there were rules.** Nothing is turned into a rule by itself. **Make it a rule…** next to a lesson, a comment or a line of the custom instructions opens it as a rule to look at and change. Once saved, the original no longer counts, so nothing counts twice. If the rule is deleted, the lesson it came from goes too.
