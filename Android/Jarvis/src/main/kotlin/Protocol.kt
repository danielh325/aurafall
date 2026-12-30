package local.aurafall.phone

import org.json.JSONObject
import java.util.UUID

/** Something Aurafall won't do without a yes. */
data class Confirm(val id: String, val what: String, /** It goes ahead by itself after these, unless the user says no. Null if it waits for a yes. */ val secondsLeft: Int? = null)

/** The hours in which nothing makes a sound by itself, and answers are quiet, in minutes since midnight. From 23:00 to 9:00 goes over midnight; the same twice is never. */
data class Quiet(val from: Int, val to: Int) {
    fun contains(minute: Int) = if (from <= to) minute in from until to else minute >= from || minute < to
    /** By the phone's own clock, so it is quiet too when it can't reach the Mac. */
    val isNow get() = java.time.LocalTime.now().let { contains(it.hour * 60 + it.minute) }

    companion object {
        fun of(from: Int, to: Int) = if (from in 0 until 1440 && to in 0 until 1440) Quiet(from, to) else null
    }
}

/** Said while the reply is still to come, such as "Just one moment." It is no answer. */
data class Aside(val id: String, val text: String, val speech: String?, val lang: Lang)

data class AgentAlert(val id: String, val text: String, val lang: Lang)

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
    /** The Mac can tell languages apart. */
    val isClever: Boolean = false,
    val agentAlerts: List<AgentAlert> = emptyList(),
    val agentAlertsReady: Boolean = false,
    /** When the Mac last heard what this phone had sent, so that it goes on listening instead. */
    val macListens: Long? = null,
    val aside: Aside? = null,
    /** Null if the user wants no quiet hours, or the Mac doesn't know them. */
    val quiet: Quiet? = null,
    /** What it says comes from a task scheduled earlier, and nobody has just asked for it. */
    val isUnasked: Boolean = false,
) {
    /** What the conversation shows as the Mac's words. */
    val shown get() = question ?: reply
    val isWorking get() = phase in setOf("thinking", "acting", "asking", "confirming", "paused")
    /** The Mac has gone on listening itself. The first state after connecting says nothing about that: it may be from an hour ago. */
    fun hasMovedSince(before: MacState?) = before != null && macListens != null && macListens != before.macListens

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
                    c.text("id")?.takeIf(ID::matches)?.let { Confirm(it, c.text("what") ?: if (lang.isChinese) "继续" else "Continue", c.optInt("secondsLeft", -1).takeIf { left -> left >= 0 }) }
                },
                speech = text("speech")?.takeIf(ID::matches),
                lang = lang,
                isClever = optBoolean("auto"),
                agentAlerts = optJSONArray("agentAlerts")?.let { list ->
                    (0 until minOf(list.length(), 24)).mapNotNull { index ->
                        val entry = list.optJSONObject(index) ?: return@mapNotNull null
                        val id = entry.text("id")?.takeIf { raw ->
                            runCatching { UUID.fromString(raw).toString().equals(raw, ignoreCase = true) }.getOrDefault(false)
                        } ?: return@mapNotNull null
                        val message = entry.text("text")?.takeIf { it.length <= 160 } ?: return@mapNotNull null
                        AgentAlert(id, message, Lang.of(entry.text("lang")))
                    }
                }.orEmpty(),
                agentAlertsReady = optBoolean("agentAlertsReady"),
                aside = optJSONObject("aside")?.let { a ->
                    val id = a.text("id")?.takeIf(ID::matches) ?: return@let null
                    Aside(id, a.text("text") ?: return@let null, a.text("speech")?.takeIf(ID::matches), Lang.of(a.text("lang")))
                },
                isUnasked = optBoolean("unasked"),
                quiet = optJSONObject("quiet")?.let { Quiet.of(it.optInt("from", -1), it.optInt("to", -1)) },
                macListens = optLong("macListens").takeIf { it > 0 },
            )
        }
    }
}

/** The Mac's answer to a request: `accepted`, `stopped`, `nothing` or `notYou`, `bye`, and `mac` if the Mac heard it too and was quicker. */
data class Answer(val status: String, val heard: String?, /** For the diary: how much it sounded like the user. */ val detail: String = "") {
    companion object {
        fun parse(json: JSONObject) = Answer(json.getString("status"), json.text("heard"), listOfNotNull(
            json.text("like")?.let { "voice $it %, needs ${json.optInt("needed")} %" },
            if (json.optBoolean("other")) "more like another saved voice" else null,
            if (json.optBoolean("leftOut")) "part left out as another voice" else null).joinToString(", "))
    }
}

/** What the Mac knows about the user's voice. */
data class VoiceState(/** It was recorded at the Mac, which comes first. */ val isReady: Boolean, /** The Mac goes by voices at all. */ val isUsed: Boolean, val mandarin: Boolean, val isKnown: Boolean) {
    companion object { fun parse(json: JSONObject) = VoiceState(json.getString("status") == "ready", json.optBoolean("isUsed"), json.optBoolean("mandarin"), json.optBoolean("isKnown")) }
}

/** The sentences to read; those from [lessons] on are to try it out. */
data class VoiceLessons(val id: String, val sentences: List<String>, val lessons: Int) {
    companion object {
        fun parse(json: JSONObject): VoiceLessons? = if (json.getString("status") != "ready") null else json.getJSONArray("sentences").let { all ->
            VoiceLessons(json.getString("id"), List(all.length()) { all.getJSONObject(it).getString("text") }, json.getInt("lessons"))
        }
    }
}

/** What came of one sentence. [why] if it has to be read again: `quiet` or `words`. In the test: whether the voice was recognized, [now] and [before] this training. */
data class ReadAloud(val why: String?, val now: Boolean, val before: Boolean) {
    companion object { fun parse(json: JSONObject) = ReadAloud(if (json.getString("status") == "ok") null else json.text("why") ?: "quiet", json.optBoolean("now"), json.optBoolean("before")) }
}

/** Whether it has learned the voice; else which sentences to read [again]. [isDifferent]: it may be somebody else. */
data class VoiceLearned(val again: List<Int>, val isDifferent: Boolean) {
    companion object {
        fun parse(json: JSONObject) = VoiceLearned(json.optJSONArray("which")?.let { which -> List(which.length(), which::getInt) }.orEmpty(), json.getString("status") == "different")
    }
}

fun JSONObject.text(key: String): String? = if (isNull(key)) null else optString(key).trim().ifEmpty { null }

/**
 * The link in the QR code on the Mac, as is, inside shared text, or as `aurafall://pair?host=…&code=…` (or with this app's own scheme).
 * With `link=` instead of `host=` it leads to the Mac without Tailscale; then [ticket] says where, and [host] is empty.
 */
data class PairingLink(val host: String, val code: String, val ticket: String? = null) {
    companion object {
        private const val CODE = "([A-Za-z0-9]{10})(?![A-Za-z0-9])"
        private val WEB = Regex("https?://([^/#?\\s]+)/?#pair=$CODE")
        private val APP = Regex("(?:aurafall|${BuildConfig.SCHEME})://pair/?\\?host=([^&\\s]+)&code=$CODE")
        private val DIRECT = Regex("(?:aurafall|${BuildConfig.SCHEME})://pair/?\\?link=(endpoint[a-z0-9]{40,1000})&code=$CODE")
        private val TAILNET = Regex("([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+ts\\.net")
        private val EMULATOR = Regex("10\\.0\\.2\\.2:\\d{1,5}")

        /** Only Macs on a Tailscale network, and only over HTTPS; debug builds may also use the emulator's own computer. */
        fun find(text: String, debug: Boolean = BuildConfig.DEBUG): PairingLink? {
            DIRECT.find(text)?.let { return PairingLink("", it.groupValues[2], it.groupValues[1]) }
            val match = WEB.find(text) ?: APP.find(text) ?: return null
            val host = match.groupValues[1].lowercase()
            val isMac = TAILNET.matches(host) && !match.value.startsWith("http:")
            return if (isMac || (debug && EMULATOR.matches(host))) PairingLink(host, match.groupValues[2]) else null
        }

        fun isMac(host: String) = TAILNET.matches(host)
        fun address(host: String) = if (EMULATOR.matches(host)) "http://$host" else "https://$host"
    }
}

private val BYE = Regex("(ok|okay|thanks|thank you|good)? ?(good)?bye( ?bye)?( jarvis)?")
private val BYE_ZH = Regex("(好|好的|谢谢|多谢)?(拜拜|再见|再見)(啦|了)?(jarvis|[贾加佳家][维威]斯)?")

/** The user is finished. A newer Mac says so itself. */
fun isGoodbye(heard: String?): Boolean {
    val words = heard.orEmpty().lowercase().replace(Regex("[^\\p{L}\\p{N}']+"), " ").trim()
    return BYE.matches(words) || BYE_ZH.matches(words.replace(" ", ""))
}

private val YES = Regex("yes|(yes )?(go ahead|do it|send it|continue|confirm|approve)")
private val NO = Regex("no|nope|no thanks|no thank you|stop|(no )?(don't|don't do it|don't send it|cancel|cancel it|cancel that)")

private val YES_ZH = setOf("是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准",
    "好呀", "好啊", "好啦", "可以呀", "可以啊", "確認", "繼續", "發送")
private val NO_ZH = setOf("不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "停", "停下", "停止", "停一下",
    "別發", "停手", "停一停")

/** True for a clear yes, false for a clear no, null for everything else. The Mac uses the same words; a mere noise can be heard as "okay". */
fun yesOrNo(heard: String?): Boolean? {
    val words = heard.orEmpty().lowercase().replace('’', '\'').replace(Regex("[^\\p{L}\\p{N}']+"), " ").trim().removeSuffix(" please")
    val chinese = words.replace(" ", "")   // some speech recognition puts spaces between the characters
    return if (YES.matches(words) || chinese in YES_ZH) true else if (NO.matches(words) || chinese in NO_ZH) false else null
}
