# Teach

Everything the user teaches ends up as text that goes to their AI. The AI itself isn't changed.

| What | Where it comes from | When it counts |
|---|---|---|
| **Rules** (`TeachRules.swift`) | **Settings › Teach › Rules**: "When …: do …", for how to say things and how to do them | Only with requests they may matter for, up to three of each kind |
| How it reports back (`Teaching.swift`) | 30 short situations, and comments on real replies | Always, as part of the instructions |
| Feedback (`ReactionLog.swift`) | "No, I meant Chrome", see [reactions.md](reactions.md) | Always, as part of the instructions |
| Custom instructions, memory | **Settings › General** | Always, as part of the instructions |

**Which rules go along.** The Mac finds them by their words, without asking an AI: a rule about invoices goes with "find the invoice from May". The most specific comes first, then the newest. What the user says in the request comes before any rule, and a rule before everything else that was taught.

**What a rule can't do.** It is refused if it is about asking first, confirmations or passwords, also when it comes from a settings file. The AI is told that rules never change when it has to ask.

**From before there were rules.** Nothing is turned into a rule by itself. **Make it a rule…** next to a lesson, a comment or a line of the custom instructions opens it as a rule to look at and change. Once saved, the original no longer counts, so nothing counts twice. If the rule is deleted, the lesson it came from goes too.
