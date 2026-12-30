package local.aurafall.phone

/** What the phone is reading out: [text], under the Mac's number for it, and the sentences of it that have begun so far. */
data class Saying(val text: String, val speech: String? = null, val begun: List<String> = emptyList())

/** What to show under the Mac's screen, and which part of it is being said, if that is known. */
data class Caption(val text: String, val now: IntRange? = null)

/** The reply that the conversation shows, also without any sound; while the phone says something else, such as an alert, that. Nothing while a yes is waited for: the question matters more. */
fun caption(ui: Ui): Caption? {
    if (ui.state?.confirm != null) return null
    val reply = ui.state?.shown ?: ui.latest
    val saying = ui.saying
    val isOther = saying != null && saying.text != reply && (saying.speech == null || saying.speech != ui.state?.speech)
    val text = (if (isOther) saying.text else reply)?.takeIf { it.isNotBlank() } ?: return null
    return Caption(text, saying?.let { said(text, it.begun) })
}

/** How long a caption stays once nothing more is said of it, in ms. Whoever [heard] it only looks up a word; without sound it has to be read. */
fun lingers(text: String, heard: Boolean): Long {
    val chinese = text.count { Character.isIdeographic(it.code) }
    val words = text.split(Regex("\\s+")).count { word -> word.any { it.isLetterOrDigit() && !Character.isIdeographic(it.code) } } + chinese / 2
    return if (heard) (3_000L + words * 80L).coerceAtMost(10_000) else (3_500L + words * 330L).coerceAtMost(60_000)
}

/** Where the last of the sentences [begun] is in [text]. They come in order, and the same one can come twice. */
private fun said(text: String, begun: List<String>): IntRange? {
    var end = 0
    var last: IntRange? = null
    for (sentence in begun) {
        val at = text.indexOf(sentence, end)
        last = if (at < 0) null else at until at + sentence.length
        if (at >= 0) end = at + sentence.length
    }
    return last
}
