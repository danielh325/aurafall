package local.aurafall.phone

/** Something to say aloud: the Mac's recording of it if there is one, otherwise the phone's own voice. */
data class Line(val text: String, val speech: String? = null)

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

    /** Call just before sending: what the Mac says until then is about something older. */
    fun sent() {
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
        val confirm = state.confirm?.takeIf { it.id != saidConfirm }
        val text = text(state)
        if (text == null) saidText = null   // the Mac has moved on, so the same words again are news
        val isNewText = state.speech == null && text != null && if (mayRepeat) !state.isWorking || text != before?.reply else text != saidText
        if (!state.isWorking) waiting = false
        if (confirm == null && speech == null && !isNewText) return null
        remember(state)
        mayRepeat = false
        return Line(confirm?.let(::ask) ?: text.orEmpty(), speech)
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
        fun ask(confirm: Confirm) = "${confirm.what.trimEnd('.')}? Say yes or no."
    }
}
