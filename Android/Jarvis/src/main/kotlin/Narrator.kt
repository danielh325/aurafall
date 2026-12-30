package local.aurafall.phone

/** Something to say aloud: the Mac's recording of it if there is one, otherwise the phone's own voice. */
data class Line(val text: String, val speech: String? = null, val lang: Lang = Lang.EN)

/** Decides what to say as the Mac's state changes. The Mac only tells a phone what is about that phone's own requests. */
class Narrator {
    /** A request from this phone still needs its reply. */
    var waiting = false; private set
    private var last: MacState? = null
    private var before: MacState? = null
    private var hasStarted = false
    private var heard: String? = null
    private var saidText: String? = null
    private var saidSpeech: String? = null
    private var saidConfirm: String? = null
    private var mayRepeat = false   // the reply to a new request can be the same words again

    private var undo: (() -> Unit)? = null

    /** Call just before sending: what the Mac says until then is about something older. */
    fun sent() {
        val was = listOf(before, waiting, hasStarted, heard, mayRepeat)
        undo = { before = was[0] as MacState?; waiting = was[1] as Boolean; hasStarted = was[2] as Boolean; heard = was[3] as String?; mayRepeat = was[4] as Boolean }
        before = last
        hasStarted = false
        heard = null
        mayRepeat = last?.question == null
        waiting = true
    }

    /** The Mac took the request and understood [heard]. Without an older state to compare with, the last one may already hold the reply. */
    fun accepted(heard: String?): Line? {
        this.heard = heard
        return if (before == null) last?.let(::next) else null
    }

    /** What was sent wasn't a request after all, so an earlier one may still need its reply, which may have come meanwhile. */
    fun takeBack(): Line? {
        undo?.invoke()
        undo = null
        return if (waiting) last?.let(::next) else null
    }

    fun giveUp() {
        waiting = false
        mayRepeat = false
    }

    fun next(state: MacState): Line? {
        val isFirst = last == null
        last = state
        if (state.isWorking) hasStarted = true
        if (waiting && !isAboutRequest(state)) return null
        if (!waiting && isFirst) {   // from before the app was opened
            remember(state)
            return null
        }
        val speech = state.speech?.takeIf { it != saidSpeech }
        val confirm = state.confirm?.takeIf { it.id != saidConfirm && it.secondsLeft == null }   // a countdown is silent
        val text = text(state)
        if (text == null) saidText = null   // the Mac has moved on, so the same words again are news
        val isNewText = state.speech == null && text != null && if (mayRepeat) !state.isWorking || text != before?.reply else text != saidText
        if (!state.isWorking) waiting = false
        if (confirm == null && speech == null && !isNewText) return null
        remember(state)
        mayRepeat = false
        // The label of an error is the only thing said that isn't in the state's language.
        val lang = if (confirm == null && (state.question ?: state.reply) == null) Lang.written(text.orEmpty()) else state.lang
        return Line(confirm?.let { ask(it, state.lang) } ?: text.orEmpty(), speech, lang)
    }

    private var saidAside: String? = null
    /** What the Mac says meanwhile. The reply is still to come, so nothing else here changes. */
    fun meanwhile(state: MacState): Line? {
        val aside = state.aside?.takeIf { waiting && it.id != saidAside } ?: return null
        saidAside = aside.id
        return Line(aside.text, aside.speech, aside.lang)
    }

    private var shownCountdown: String? = null
    /** True once for each step that goes ahead by itself. */
    fun beginsCountdown(state: MacState): Boolean {
        val id = state.confirm?.takeIf { it.secondsLeft != null }?.id ?: return false
        return (id != shownCountdown).also { shownCountdown = id }
    }

    private fun isAboutRequest(state: MacState): Boolean {
        val old = before
        return hasStarted || (heard != null && state.heard == heard) ||
            (old != null && (state.reply != old.reply || state.speech != old.speech || state.heard != old.heard))
    }

    private fun text(state: MacState) = state.question ?: state.reply ?: state.label.takeIf { waiting && state.phase == "error" }

    private fun remember(state: MacState) {
        saidText = text(state)
        state.speech?.let { saidSpeech = it }
        state.confirm?.let { saidConfirm = it.id }
    }

    companion object {
        /** In the Mac's language, not the phone's, so that one voice can say all of it. */
        fun question(confirm: Confirm, lang: Lang) = confirm.what.trimEnd('.', '。') + if (lang.isChinese) "？" else "?"
        fun ask(confirm: Confirm, lang: Lang = Lang.EN) = question(confirm, lang) + when (lang) { Lang.ZH -> "请说“可以”或“取消”。"; Lang.EN -> " Say yes or no." }
    }
}
