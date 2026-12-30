package local.aurafall.phone

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.UUID
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import org.json.JSONException
import org.json.JSONObject

/** The Mac answered, and the answer is no. Trying again won't help. */
class Refused(val status: Int, message: String) : Exception(message)

/** No answer yet. [why] is the Mac's own reason, e.g. that it is still getting ready; without one, Aurafall isn't open there. */
class NotReady(val why: String?) : IOException(why ?: "${BuildConfig.NAME} isn't open on your Mac.")

/** The Mac's screen as an image file. Without a [tag] the Mac is an older one that doesn't wait for changes. */
class Picture(val tag: String?, val file: ByteArray, val scroll: Int? = null)

/** The phone recorded this without a button: where the name ends in it, in ms, if it was said. */
class ByItself(val nameEnds: Int?, /** Said right after its name, so it is surely meant for the Mac. */ val isCalled: Boolean = false)

/** Which device answers a locally detected greeting. */
enum class Call { PHONE, MAC }

/** Something said to the Mac, perhaps in answer to [confirm]. Keeps its id for every try, so it never runs twice. */
class Request(val type: String, val body: ByteArray, val confirm: Confirm? = null, val lang: String = Lang.EN.code, val byItself: ByItself? = null, private val saidAt: Long = System.currentTimeMillis(),
              val id: String = UUID.randomUUID().toString(), val uploaded: Int = 0,
              /** Whoever talks to a locked phone, or presses something on it, may be anyone. */
              val isLocked: Boolean = false,
              /** Also when the headphones' button was pressed, which belongs to whoever wears them. */
              val isPhoneLocked: Boolean = isLocked) {
    val isSpoken get() = type == WAV
    /** How long somebody spoke, in ms. */
    val duration get() = if (isSpoken) (body.size - 44).coerceAtLeast(0) / 32 else 0
    /** A recording in less space, made once however often it is tried. */
    val smaller: Pair<String, ByteArray>? by lazy { if (isSpoken) compress(body.copyOfRange(44, body.size))?.let { AAC to it } else null }
    private val born = System.currentTimeMillis()

    /** How long to try, at most 2 minutes. The Mac only knows for 10 what it has already done, so half a minute before that it's over. */
    fun timeLeft(now: Long = System.currentTimeMillis()): Long = (born + 570_000 - now).coerceIn(0, 120_000)

    /** How long ago they finished saying it. The Mac may have heard it itself, and tells by that. */
    fun ago(now: Long = System.currentTimeMillis()): Long = (now - saidAt).coerceAtLeast(0)

    companion object {
        const val AUTO = "auto"
        var compress: (ByteArray) -> ByteArray? = { aac(it) }   // tests on a computer have no Android to do it
        fun spoken(pcm: ByteArray, confirm: Confirm?, lang: String = Lang.EN.code, byItself: ByItself? = null, saidAt: Long = System.currentTimeMillis()) = Request(WAV, wav(pcm), confirm, lang, byItself, saidAt)
        fun typed(text: String, lang: String = Lang.EN.code) = Request(JSON, JSONObject().put("text", text).toString().toByteArray(), lang = lang)
    }
}

/** Repeats [attempt] until the Mac answers, or returns null after [limit]. [pause] may return early, e.g. when the network is back. */
suspend fun <T : Any> untilAnswered(
    limit: Long, now: () -> Long, pause: suspend (Long) -> Unit, attempt: suspend (left: Long) -> T,
): T? {
    val end = now() + limit
    var wait = 500L
    while (true) {
        val left = end - now()
        if (left <= 0) return null
        try { return attempt(left) } catch (_: IOException) { }   // counted as no answer; the caller tells the user
        pause(wait.coerceAtMost((end - now()).coerceAtLeast(0)))
        wait = (wait * 2).coerceAtMost(8_000)
    }
}

/** What the Mac says when it takes a new phone. [host] is where it is on Tailscale, if it is there as well. */
class Welcome(val token: String, val name: String?, val host: String?)

/** One picture of the Mac's screen as part of a video, or what changed since the last. Not [isNew] if it only makes the last one sharper. */
class Frame(val number: Int, val width: Int, val height: Int, val delay: Int, val isNew: Boolean, val data: ByteArray, val scroll: Int? = null)

/** "Phone protocol, version 1" from docs/ecosystem.md. No answer is an [IOException], a refusal is [Refused]. */
class Mac(private val route: Route, private val token: String? = null) {
    constructor(address: String, token: String? = null) : this(HttpRoute(address), token)

    /** Without Tailscale: then the screen is a video. */
    val isDirect get() = route.isDirect

    suspend fun pair(code: String, name: String): Welcome {
        val body = JSONObject().put("code", code).put("name", name).put("platform", "android")
        return call("POST", "/v1/pair", JSON, body.toString().toByteArray()) { answer(it) { json -> Welcome(json.getString("token"), json.text("mac"), json.text("host")) } }
    }

    /** False once this Mac has shown that it can't tell whether a sentence is whole. */
    @Volatile var judges = true

    /** Whether what was sent up to byte [offset] sounds like a whole sentence. */
    suspend fun isWhole(id: String, offset: Int): Boolean =
        call("POST", "/v1/audio/whole", left = 1_500, headers = mapOf("X-Request-ID" to id, "X-Offset" to "$offset")) { answer(it) { json -> json.getBoolean("whole") } }

    /** Whether somebody is talking over the reply [speech], going by the words in [pcm]. [isSure]: the phone knows how its own voice sounds in this room. [isNamed]: it only wants to know
     * whether "Hey Jarvis" or "bye" is in there. */
    suspend fun isTheirs(speech: String, pcm: ByteArray, isSure: Boolean, isNamed: Boolean, lang: String): Boolean =
        call("POST", "/v1/overheard", "audio/x-jarvis-pcm", pcm, 2_500, headers = mapOf("X-Speech" to speech, "X-Sure" to if (isSure) "1" else "0", "X-Named" to if (isNamed) "1" else "0", "X-Language" to lang)) { answer(it) { json -> json.getBoolean("theirs") } }

    suspend fun audio(id: String, lang: String, offset: Int, bytes: ByteArray, preview: Boolean) {
        val headers = mapOf("X-Request-ID" to id, "X-Language" to lang, "X-Offset" to "$offset", "X-Preview" to if (preview) "1" else "0")
        call("POST", "/v1/audio", "audio/x-jarvis-pcm", bytes, 1_500, headers = headers) { }
    }

    /** Tells the Mac that this phone has heard its name and answers, so that the Mac doesn't. An older one decides itself. */
    suspend fun called(): Call = call("POST", "/v1/called", left = 1_600, headers = mapOf("X-Answers" to "1")) {
        answer(it) { json -> if (json.getString("status") == "mac") Call.MAC else Call.PHONE }
    }

    /** Whether [pcm] has "Hey Jarvis" in it, which this phone isn't sure of: `yes`, and then this phone answers, `noName` or `notYou`. */
    suspend fun isName(pcm: ByteArray): String =
        call("POST", "/v1/wake", WAV, wav(pcm), 2_000, headers = mapOf("X-Nearly" to "1", "X-Answers" to "1")) { answer(it) { json -> json.getString("status") } }

    // Reading aloud, so that the Mac knows the user's voice through this phone. See `PhoneTraining.swift`.

    suspend fun voice(): VoiceState = call("GET", "/v1/voice") { answer(it, VoiceState::parse) }
    /** Only once the phone knows that its owner is there. Null if the Mac doesn't know their voice itself yet. */
    suspend fun beginVoice(mandarin: Boolean): VoiceLessons? =
        call("POST", "/v1/voice/begin", JSON, JSONObject().put("owner", true).put("mandarin", mandarin).toString().toByteArray()) { answer(it, VoiceLessons::parse) }
    suspend fun readAloud(id: String, index: Int, pcm: ByteArray): ReadAloud =
        call("POST", "/v1/voice/sentence", WAV, wav(pcm), headers = mapOf("X-Training" to id, "X-Index" to "$index")) { answer(it, ReadAloud::parse) }
    suspend fun learnVoice(id: String): VoiceLearned = call("POST", "/v1/voice/learn", headers = mapOf("X-Training" to id)) { answer(it, VoiceLearned::parse) }

    suspend fun say(request: Request, left: Long): Answer {
        fun result(reply: Reply) = answer(reply, Answer::parse)
        if (request.uploaded > 0) {
            val tail = request.body.copyOfRange(44 + request.uploaded, request.body.size)
            try {
                return call("POST", "/v1/say", "audio/x-jarvis-pcm", tail, left, request,
                    headers = mapOf("X-Offset" to request.uploaded.toString()), smaller = { null }, read = ::result)
            } catch (e: Refused) {
                if (e.status != 409 && e.status != 415) throw e
            }
        }
        return call("POST", "/v1/say", request.type, request.body, left, request, read = ::result)
    }

    suspend fun confirm(id: String, approve: Boolean, left: Long) =
        call("POST", "/v1/confirm", JSON, JSONObject().put("id", id).put("approve", approve).toString().toByteArray(), left) { }

    suspend fun acknowledgeAgentAlert(id: String) =
        call("POST", "/v1/agent-alert/ack", JSON, JSONObject().put("id", id).toString().toByteArray()) { }

    suspend fun stop(left: Long) = call("POST", "/v1/stop", left = left) { }
    suspend fun unpair() = call("POST", "/v1/unpair", left = 5_000) { }
    suspend fun speech(id: String): ByteArray {
        if (!isDirect) return call("GET", "/v1/speech/$id", left = 15_000) { it.body.readBytes() }
        val sound = ByteArrayOutputStream()   // in parts it is smaller
        if (speechParts(id, 0) { sound.write(it) }.isNotEmpty()) throw Refused(404, "No sound")
        return wav(sound.toByteArray(), SPEECH_RATE)
    }

    /** The reply's sound while the Mac is still making it: 16-bit mono at [SPEECH_RATE], from byte [from] on. Returns what it couldn't say of it, mostly nothing.
     * [onSentence] gets the words of each sentence just before its sound; an older Mac doesn't tell. */
    suspend fun speechParts(id: String, from: Int, onSentence: ((String) -> Unit)? = null, onSound: (ByteArray) -> Unit): String =
        call("GET", "/v1/speech/$id/parts", left = 15_000, headers = listOfNotNull("X-From" to "$from", onSentence?.let { "X-Says" to "1" }).toMap()) { c ->
            DataInputStream(c.body.buffered()).use { sound ->
                var rest: String? = null
                while (rest == null) {
                    val kind = sound.readByte().toInt()
                    val size = sound.readInt()
                    if (size !in 0..MAX_PART) throw IOException("Not a part of a reply")
                    val part = ByteArray(size)
                    sound.readFully(part)
                    when (kind) { 0 -> rest = String(part); 2 -> onSound(unpack(part)); 3 -> onSentence?.invoke(String(part)); else -> onSound(part) }
                }
                rest
            }
        }

    /** The next picture of the screen that isn't the one tagged [after], or null if nothing changes for a while. [view] is the same as long as somebody looks. */
    suspend fun watch(view: String, after: String?): Picture? =
        call("GET", "/v1/screen", headers = listOfNotNull("X-Live" to view, after?.let { "If-None-Match" to it }).toMap(), isKept = true) { c ->
            if (c.status == 204) null else Picture(c.header("ETag"), c.body.readBytes(), c.header("X-Scroll")?.toIntOrNull())
        }

    /** Scrolls the Mac's active window by [pixels], down if positive, for whoever looks at [view]. Never sent twice: a page that moves long after the tap would only confuse.
     * [id] comes back with the first picture that shows it. Returns how the phone is connected. */
    suspend fun scroll(view: String, id: Int, pixels: Int): String =
        call("POST", "/v1/scroll", JSON, JSONObject().put("id", id).put("by", pixels).toString().toByteArray(), SCROLL_MS, headers = mapOf("X-Live" to view), isKept = true) { answer(it) { json -> json.getString("way") } }

    /** The Mac's settings once they differ from those tagged [after], or null if nothing changes for a while. An older Mac refuses with 404. */
    suspend fun settings(after: String?, lang: String): MacSettings? =
        call("GET", "/v1/settings", headers = listOfNotNull("X-Language" to lang, after?.let { "If-None-Match" to it }).toMap(), isKept = true) { c ->
            if (c.status == 204) null else answer(c, MacSettings::parse)
        }

    /** One change of them. The same [id] never counts twice. */
    suspend fun change(body: JSONObject, id: String, lang: String, isLocked: Boolean, left: Long): Changed =
        call("POST", "/v1/settings/change", JSON, body.toString().toByteArray(), left, headers = listOfNotNull("X-Request-ID" to id, "X-Language" to lang, if (isLocked) "X-Phone-Locked" to "1" else null).toMap()) { answer(it, Changed::parse) }

    /**
     * The screen as video until it is over; returns why, in the Mac's words. [onFrame] gets a function to call once the picture can be seen, and may hold the
     * thread. What is reported back tells the Mac how fast it may go. The parts are described in `ScreenVideo.swift`.
     */
    suspend fun film(view: String, onFrame: (Frame, shown: () -> Unit) -> Unit): String =
        call("GET", "/v1/screen/video", left = SILENCE_MS, headers = mapOf("X-Live" to view, "X-Scrolls" to "1")) { reply ->
            fun report(kind: Int, number: Int) = reply.report(ByteBuffer.allocate(5).put(kind.toByte()).putInt(number).array())
            fun DataInputStream.part(limit: Int) = ByteArray(readInt().also { if (it !in 0..limit) throw IOException("Not a picture") }).also(::readFully)
            val input = DataInputStream(reply.body)
            var why: String? = null
            var scroll: Pair<Int, Int>? = null   // and the picture that shows it
            while (why == null) when (input.readByte().toInt()) {
                0 -> why = String(input.part(4096))
                1 -> {
                    val size = input.readInt()
                    val number = input.readInt()
                    val width = input.readUnsignedShort()
                    val height = input.readUnsignedShort()
                    val delay = input.readUnsignedShort()
                    val isNew = input.readByte().toInt() == 1
                    if (size !in 0..MAX_FRAME) throw IOException("Not a picture")
                    val data = ByteArray(size).also(input::readFully)
                    report(1, number)
                    onFrame(Frame(number, width, height, delay, isNew, data, scroll?.takeIf { it.second == number }?.first)) { report(2, number) }
                }
                3 -> scroll = input.readInt() to input.readInt()
            }
            why
        }

    /** The Mac's state, now and after every change, until the connection ends. [onSign] is called for every sign of life. */
    fun events(onSign: () -> Unit): Flow<MacState> = channelFlow {
        call("GET", "/v1/events", left = SILENCE_MS) { c ->
            c.body.bufferedReader().useLines { lines ->
                val data = StringBuilder()
                for (line in lines) {
                    onSign()
                    when {
                        line.startsWith("data:") -> data.append(line.substring(5))
                        line.isEmpty() && data.isNotEmpty() -> {
                            val state = try { MacState.parse(data.toString()) } catch (e: JSONException) { throw IOException(e) }
                            data.clear()
                            trySendBlocking(state)
                        }
                    }
                }
            }
        }
    }

    /** Ends every connection, because the network they were made on is gone. */
    fun hangUp() = route.hangUp()
    /** Nobody uses the app now. */
    suspend fun rest() = route.rest()

    private suspend fun <T> call(
        method: String, path: String, type: String? = null, body: ByteArray = ByteArray(0), left: Long = ANSWER_MS, request: Request? = null,
        headers: Map<String, String> = emptyMap(), isKept: Boolean = false, smaller: () -> Pair<String, ByteArray>? = { request?.smaller }, read: (Reply) -> T,
    ): T {
        val all = headers + listOfNotNull(
            token?.let { "Authorization" to "Bearer $it" }, type?.let { "Content-Type" to it },
            request?.let { "X-Request-ID" to it.id }, request?.let { "X-Language" to it.lang },
            request?.byItself?.nameEnds?.let { "X-Name-Ends" to "$it" }, if (request?.isLocked == true) "X-Locked" to "1" else null,
            request?.byItself?.let { "X-By-Itself" to "1" },
            request?.takeIf { it.isPhoneLocked }?.let { "X-Phone-Locked" to "1" },
            request?.takeIf { it.isSpoken && it.byItself?.isCalled != false }?.let { "X-Called" to "1" },   // with the button too. The Mac then says "one moment" if it takes long.
            request?.let { "X-Knows" to "aside, countdown" },   // it tells that from a reply, and shows a step that goes ahead by itself
            request?.let { "X-Parts" to "1" },   // this app plays a reply as it is made
            if (method == "POST") "X-Aurafall" to "1" else null)
        val late = { request?.let { mapOf("X-Spoken-Ago" to "${it.ago()}") } ?: emptyMap() }
        return route.send(Outgoing(method, path, all, body, left, isKept, smaller, late)) { reply ->
            if (reply.status in 200..299) return@send read(reply)
            val why = sentence(reply) ?: throw NotReady(null)   // only the Mac gives a reason; without one this is Tailscale's answer
            throw if (reply.status >= 500 || reply.status == 408) NotReady(why) else Refused(reply.status, why)
        }
    }

    private fun <T> answer(reply: Reply, read: (JSONObject) -> T): T = try {
        read(JSONObject(reply.body.bufferedReader().readText()))
    } catch (e: JSONException) { throw IOException(e) }

    private fun sentence(reply: Reply): String? = try {
        JSONObject(reply.body.bufferedReader().readText()).text("error")
    } catch (_: JSONException) { null } catch (_: IOException) { null }

    companion object {
        private const val ANSWER_MS = 30_000L
        private const val MAX_PART = 1 shl 20
        private const val MAX_FRAME = 1 shl 23
        private const val SCROLL_MS = 3_000L
        const val SPEECH_RATE = 24_000
        /** The Mac sends at least a comment every 15 s. */
        const val SILENCE_MS = 40_000L
    }
}

private const val JSON = "application/json"
private const val WAV = "audio/wav"
private const val AAC = "audio/aac"
