package local.aurafall.phone

import org.json.JSONObject

/** Something Aurafall won't do without a yes. */
data class Confirm(val id: String, val what: String)

/** What the Mac is doing: the state in "Phone protocol, version 1" (docs/ecosystem.md). Always complete. */
data class MacState(
    val seq: Long,
    val phase: String,
    val label: String? = null,
    val heard: String? = null,
    val reply: String? = null,
    val question: String? = null,
    val confirm: Confirm? = null,
    val speech: String? = null,
    /** Of the reply, the question or the confirmation. */
    val lang: Lang = Lang.EN,
) {
    val isWorking get() = phase in setOf("thinking", "acting", "asking", "confirming", "paused")

    companion object {
        /** Speech and confirmation ids become part of a request, so anything unexpected is dropped. */
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")

        fun parse(json: String): MacState = JSONObject(json).run {
            val lang = Lang.of(text("lang"))
            MacState(
                seq = getLong("seq"),
                phase = getString("phase"),
                label = text("label"),
                heard = text("heard"),
                reply = text("reply"),
                question = text("question"),
                confirm = optJSONObject("confirm")?.let { c ->
                    c.text("id")?.takeIf(ID::matches)?.let { Confirm(it, c.text("what") ?: if (lang == Lang.ZH) "继续" else "Continue") }
                },
                speech = text("speech")?.takeIf(ID::matches),
                lang = lang,
            )
        }
    }
}

/** The Mac's answer to a request: `accepted`, `stopped`, `nothing` or `notYou`. */
data class Answer(val status: String, val heard: String?)

fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).trim().ifEmpty { null }

/** The link in the QR code on the Mac, as is, inside shared text, or as `aurafall://pair?host=…&code=…` (or with this app's own scheme). */
data class PairingLink(val host: String, val code: String) {
    companion object {
        private const val CODE = "([A-Za-z0-9]{10})(?![A-Za-z0-9])"
        private val WEB = Regex("https?://([^/#?\\s]+)/?#pair=$CODE")
        private val APP = Regex("(?:aurafall|${BuildConfig.SCHEME})://pair/?\\?host=([^&\\s]+)&code=$CODE")
        private val TAILNET = Regex("([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+ts\\.net")
        private val EMULATOR = Regex("10\\.0\\.2\\.2:\\d{1,5}")

        /** Only Macs on a Tailscale network, and only over HTTPS; debug builds may also use the emulator's own computer. */
        fun find(text: String, debug: Boolean = BuildConfig.DEBUG): PairingLink? {
            val match = WEB.find(text) ?: APP.find(text) ?: return null
            val host = match.groupValues[1].lowercase()
            val isMac = TAILNET.matches(host) && !match.value.startsWith("http:")
            return if (isMac || (debug && EMULATOR.matches(host))) PairingLink(host, match.groupValues[2]) else null
        }

        fun address(host: String) = if (EMULATOR.matches(host)) "http://$host" else "https://$host"
    }
}

private val YES = Regex("yes|(yes )?(go ahead|do it|send it|continue|confirm|approve)")
private val NO = Regex("no|nope|no thanks|no thank you|stop|(no )?(don't|don't do it|don't send it|cancel|cancel it|cancel that)")

private val YES_ZH = setOf("是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准")
private val NO_ZH = setOf("不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "停", "停下", "停止", "停一下")

/** True for a clear yes, false for a clear no, null for everything else. The Mac uses the same words; a mere noise can be heard as "okay". */
fun yesOrNo(heard: String?): Boolean? {
    val words = heard.orEmpty().lowercase().replace('’', '\'').replace(Regex("[^\\p{L}\\p{N}']+"), " ").trim().removeSuffix(" please")
    val chinese = words.replace(" ", "")   // some speech recognition puts spaces between the characters
    return if (YES.matches(words) || chinese in YES_ZH) true else if (NO.matches(words) || chinese in NO_ZH) false else null
}
