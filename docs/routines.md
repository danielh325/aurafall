# Routines

What the AI did with one fixed list of steps is done again without it: at once, and without using the plan.

1. **Kept.** `RoutineTrace` (`RoutineRun.swift`) writes down what was really done for a request, over all of the AI's goes. A click on a place becomes the name of what is there, if nothing else in the window is called that. The AI says whether the same words on another day would need the same steps.
2. **Blanks.** `RoutineBlanks.swift` compares two requests with the same steps. If all that differs is what the user said each time, that becomes a blank: "search YouTube for {search}". Which app or site it is and which keys are pressed never do.
3. **Found.** `SavedRoutines` looks for the exact words, then for a phrase whose blanks fit in only one way. "… and then open Notes", "it" or "him", and "no wait" don't fit, so the AI does those.
4. **Done.** If a step fails, the AI is told what was done and goes on from there. After failing twice in a row, a routine is dropped and learned afresh.
5. **Taught since.** A rule in **Settings › Teach** about the same thing that is newer than the routine goes first. Then the AI does it once more, the new way.

**Never kept:** anything that waits for a yes, clicks without a name, "this" or "again", passwords and codes, and words such as delete, push or sudo.

Up to 1000 are kept, encrypted. When there are more, the one used least and longest ago makes room, but never one the user has given a phrase.
