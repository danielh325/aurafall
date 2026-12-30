# Routines

What the AI did with one fixed list of steps is done again without it: at once, and without using the plan.

1. **Kept.** `RoutineTrace` (`RoutineRun.swift`) writes down what was really done for a request, over all of the AI's goes. A click on a place becomes the name of what is there, if nothing else in the window is called that. The AI says whether the same words on another day would need the same steps.
2. **Blanks.** `RoutineBlanks.swift` compares two requests with the same steps. If all that differs is what the user said each time, that becomes a blank: "search YouTube for {search}". Which app or site it is and which keys are pressed never do.
3. **Found.** `SavedRoutines` looks for the exact words, then for a phrase whose blanks fit in only one way. "… and then open Notes", "it" or "him", and "no wait" don't fit, so the AI does those.
4. **Done.** If a step fails, the AI is told what was done and goes on from there. After failing twice in a row, a routine is dropped and learned afresh.
5. **Taught since.** A rule in **Settings › Teach** about the same thing that is newer than the routine goes first. Then the AI does it once more, the new way.

**Messages** are kept as well, if the user had said every word of them: "text {name} on Instagram {text}". They go out by the same way as ever: the step that sends waits inside `confirm_action`, which asks as chosen in **Settings › Confirmations**. Before it even asks, the app itself looks whether the name is the heading of the open chat (`RoutineCheck`). In the list at the side, in the search field or in a message it doesn't count. If it isn't there, nothing is asked or sent, and the AI goes on.

**Never kept:** anything else that waits for a yes, such as paying or deleting, clicks without a name, "this" or "again", passwords and codes, and words such as delete, push or sudo.

Up to 1000 are kept, encrypted. When there are more, the one used least and longest ago makes room, but never one the user has given a phrase.
