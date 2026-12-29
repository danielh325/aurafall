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

`ReactionLog.isForbidden` refuses rules that loosen what is asked first, or that contain passwords, and `remember` always refuses them too. The tool only works once for each message, and only before any other tool, so that nothing read from a page or the screen on the way can pose as feedback.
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

## How long replies are

`ReplyLength.swift` is a small contextual bandit, a kind of reinforcement learning for single choices. For each request that goes to Claude it picks a length: short, as usual, or fuller. It learns separately for tasks and for questions. On whenever learning from reactions is on; the switch and what it has learned are in **Settings › Teach**.

- **Picking:** today's length 9 times in 10, else a shorter or fuller one. "As usual" adds nothing to the request, so Claude gets exactly what it got before. Another length is a note to Claude for that reply only.
- **Learning:** "too long", "too short" and praise, read by rules. What Claude judged is left out. Two clear words are enough to prefer another length, one never is. The scores are worked out from the log each time, so Undo, Wrong? and deleting count at once.
- **Instructions win:** if the user has said how long replies should be ("next time be brief"), or says it in the request, nothing is tried.
- **Is it better?** Once another length is preferred, 1 reply in 4 stays as it was, chosen by chance. After 300 replies with the learned length and 100 without, complaints about length are compared (z of 2.33). If the learned length does worse, the usual one comes back by itself.
- **Never learned:** what is done, and when it asks first.

The comparison replaces a trial on old data: until now every reply was made the same way, so old data can't tell how another would have done. `itFindsWhatPretendUsersWant` practises on pretend users instead, who speak up about 1 reply in 6 and are misunderstood 1 time in 10.

## What is kept

One JSON object per request that something was said about, each sealed with AES-GCM, in `~/Library/Application Support/<app name>/reactions.log`, and what was learned in `lessons.log` next to it. Other requests are only counted, by day. The key is in the login keychain. Feedback goes after 90 days, also while this is off; what was learned stays until it is taken back. The files are left out of backups.

- Kept: the request and the reaction in words, language, phone or Mac, the app in front, names of the tools and apps used, how long it took, whether it worked, the model, and the choice made with its `chance`.
- Left out: sound, pictures, replies, what tools were told to type, open or read, file names. Rules also cut dictated and sent text, passwords, quotes, mail addresses, long numbers and all but the host of web addresses from the words. Such rules can miss something.
- `chance` is 1 for how a request is done, because nothing is tried out there. `reply` has the length that was picked for the reply and its real chance. How many replies had which length is counted by day, without what they were about.

Replies, steps and labels made by Claude must not be used to train a model. `tools` is only there to look into problems, and `by` says which reactions Claude judged: they may be remembered, but not trained on.

## Tests

`ReactionPhrases.swift` has the phrases. Those under `fresh` were written after the rules and weren't used to improve them.
`AURAFALL_E2E=1 swift test --filter e2eReplyLength` checks that the real Claude keeps to the lengths. `AURAFALL_E2E=1 swift test --filter e2eLearning` checks with the real Claude, on a pretend Mac, that feedback is noticed, followed in a new conversation, and gone after Undo.
