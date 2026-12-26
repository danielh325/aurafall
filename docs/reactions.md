# Learning from reactions

The user says what they think of a result, and it is remembered for next time. Off until **Settings › Teach › Learn from my reactions** is on; until then nothing is kept, Claude has no extra tool and everything works as without it.

1. `Reaction.swift` reads short, clear words by rules, in English and Chinese: praise, wrong, correction, undone, too long.
2. `ReactionLog.swift` puts them with what they are about: the work under way, or what was finished in the last 60 seconds for the same person at the same place.
   "Undo" counts for 20 seconds, and the same request again within 90 seconds counts as a repeat. Stop, answers to a question and answers to a confirmation are never feedback, except that stopping work counts a little against it.
   A short answer to a reply that ended with a question goes on with the same request.
3. Claude has one more tool, `learn_from_feedback`. It also notices what the rules can't, up to ten minutes later, and makes a short rule of it ("“浏览器” means Chrome"). The rules are part of its instructions from then on.
4. A request that was corrected no longer takes a shortcut or a saved routine, as those got it wrong. Pure praise and "forget that" are answered at once, without Claude.
5. `ReactionSettings.swift` shows each request with what was said about it and what was learned. **Undo** takes back what was learned, **Wrong?** also cancels the reward.

## What can't be learned

`ReactionLog.isForbidden` refuses rules that loosen what is asked first, or that contain passwords, and `remember` refuses them too while this is on. The tool only works once for each message, and only before any other tool, so that nothing read from a page or the screen on the way can pose as feedback.
The instructions say that rules never change confirmations. As before, most confirmations depend on Claude calling `confirm_action`.

## Rewards, for later

| Reaction | Value |
|---|---|
| praise | +1 |
| wrong | -1 |
| undone | -0.8 |
| correction | -0.7 |
| asked again, or about how it was told | -0.5 |
| stopped | -0.3 |
| nothing said, or unclear | none |

The reward is the value times how sure the rules are. The latest word counts. Rewards for how something was told are kept apart from those for what was done.

## What is kept

One JSON object per request that something was said about, each sealed with AES-GCM, in `~/Library/Application Support/<app name>/reactions.log`, and what was learned in `lessons.log` next to it. Other requests are only counted, by day. The key is in the login keychain. Feedback goes after 90 days, also while this is off; what was learned stays until it is taken back. The files are left out of backups.

- Kept: the request and the reaction in words, language, phone or Mac, the app in front, names of the tools and apps used, how long it took, whether it worked, the model, and the choice made with its `chance`.
- Left out: sound, pictures, replies, what tools were told to type, open or read, file names. Rules also cut dictated and sent text, passwords, quotes, mail addresses, long numbers and all but the host of web addresses from the words. Such rules can miss something.
- `chance` is always 1, because nothing is tried out yet. So this data gives a starting point and real corrections, but can't show how another choice would have done.

Replies, steps and labels made by Claude must not be used to train a model. `tools` is only there to look into problems, and `by` says which reactions Claude judged: they may be remembered, but not trained on.

## Tests

`ReactionPhrases.swift` has the phrases. Those under `fresh` were written after the rules and weren't used to improve them.
`AURAFALL_E2E=1 swift test --filter e2eLearning` checks with the real Claude, on a pretend Mac, that feedback is noticed, followed in a new conversation, and gone after Undo.
