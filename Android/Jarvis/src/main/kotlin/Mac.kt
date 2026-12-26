package local.aurafall.phone

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject

/** The Mac answered, and the answer is no. Trying again won't help. */
class Refused(val status: Int, message: String) : Exception(message)

/** No answer yet. [why] is the Mac's own reason, e.g. that it is still getting ready; without one, Aurafall isn't open there. */
class NotReady(val why: String?) : IOException(why ?: "${BuildConfig.NAME} isn't open on your Mac.")

/** The Mac's screen as an image file. Without a [tag] the Mac is an older one that doesn't wait for changes. */
class Picture(val tag: String?, val file: ByteArray)

/** Something said to the Mac, perhaps in answer to [confirm]. Keeps its id for every try, so it never runs twice. */
class Request(val type: String, val body: ByteArray, val confirm: Confirm? = null, val lang: Lang = Lang.EN) {
    val id = UUID.randomUUID().toString()
    val isSpoken get() = type == WAV
    private val born = System.currentTimeMillis()

    /** How long to try, at most 2 minutes. The Mac only knows for 10 what it has already done, so half a minute before that it's over. */
    fun timeLeft(now: Long = System.currentTimeMillis()): Long = (born + 570_000 - now).coerceIn(0, 120_000)

    companion object {
        fun spoken(pcm: ByteArray, confirm: Confirm?, lang: Lang = Lang.EN) = Request(WAV, wav(pcm), confirm, lang)
        fun typed(text: String, lang: Lang = Lang.EN) = Request(JSON, JSONObject().put("text", text).toString().toByteArray(), lang = lang)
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

/** "Phone protocol, version 1" from docs/ecosystem.md. No answer is an [IOException], a refusal is [Refused]. */
class Mac(private val address: String, private val token: String? = null) {
    private val open: MutableSet<HttpURLConnection> = ConcurrentHashMap.newKeySet()

    /** Returns the token and the Mac's name. */
    suspend fun pair(code: String, name: String): Pair<String, String?> {
        val body = JSONObject().put("code", code).put("name", name).put("platform", "android")
        return call("POST", "/v1/pair", JSON, body.toString().toByteArray()) { answer(it) { json -> json.getString("token") to json.text("mac") } }
    }

    suspend fun say(request: Request, left: Long): Answer =
        call("POST", "/v1/say", request.type, request.body, left, request) {
            answer(it) { json -> Answer(json.getString("status"), json.text("heard")) }
        }

    suspend fun confirm(id: String, approve: Boolean, left: Long) =
        call("POST", "/v1/confirm", JSON, JSONObject().put("id", id).put("approve", approve).toString().toByteArray(), left) { }

    suspend fun stop(left: Long) = call("POST", "/v1/stop", left = left) { }
    suspend fun unpair() = call("POST", "/v1/unpair", left = 5_000) { }
    suspend fun speech(id: String): ByteArray = call("GET", "/v1/speech/$id", left = 15_000) { c -> c.inputStream.use { it.readBytes() } }

    /** The next picture of the screen that isn't the one tagged [after], or null if nothing changes for a while. [view] is the same as long as somebody looks. */
    suspend fun watch(view: String, after: String?): Picture? =
        call("GET", "/v1/screen", headers = listOfNotNull("X-Live" to view, after?.let { "If-None-Match" to it }).toMap(), isKept = true) { c ->
            if (c.responseCode == 204) null else Picture(c.getHeaderField("ETag"), c.inputStream.use { it.readBytes() })
        }

    /** The Mac's state, now and after every change, until the connection ends. [onSign] is called for every sign of life. */
    fun events(onSign: () -> Unit): Flow<MacState> = channelFlow {
        call("GET", "/v1/events", left = SILENCE_MS) { c ->
            c.inputStream.bufferedReader().useLines { lines ->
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
    fun hangUp() = open.forEach { it.disconnect() }

    private suspend fun <T> call(
        method: String, path: String, type: String? = null, body: ByteArray = ByteArray(0), left: Long = ANSWER_MS, request: Request? = null,
        headers: Map<String, String> = emptyMap(), isKept: Boolean = false, read: (HttpURLConnection) -> T,
    ): T = coroutineScope {
        val c = URL(address + path).openConnection() as HttpURLConnection
        open += c
        // Always a new connection: a kept one may have died with the last network, and finding that out takes longer than a handshake. Pictures of the
        // screen are the exception, as they follow each other closely.
        var mayStay = false
        val hangUp = launch(start = CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { if (!mayStay) c.disconnect() } }
        try {
            withContext(Dispatchers.IO) {
                c.requestMethod = method
                c.instanceFollowRedirects = false   // a redirect could carry the token elsewhere
                c.useCaches = false
                c.connectTimeout = left.coerceIn(1, CONNECT_MS).toInt()
                c.readTimeout = left.coerceIn(1, maxOf(ANSWER_MS, SILENCE_MS)).toInt()
                c.setRequestProperty("Accept-Encoding", "identity")
                token?.let { c.setRequestProperty("Authorization", "Bearer $it") }
                type?.let { c.setRequestProperty("Content-Type", it) }
                headers.forEach(c::setRequestProperty)
                request?.let {
                    c.setRequestProperty("X-Request-ID", it.id)
                    c.setRequestProperty("X-Language", it.lang.code)
                }
                if (method == "POST") {
                    c.setRequestProperty("X-Aurafall", "1")
                    c.doOutput = true
                    c.setFixedLengthStreamingMode(body.size)
                    c.outputStream.use { it.write(body) }
                }
                val status = c.responseCode
                if (status in 200..299) return@withContext read(c).also { mayStay = isKept }
                val why = sentence(c) ?: throw NotReady(null)   // only the Mac gives a reason; without one this is Tailscale's answer
                throw if (status >= 500 || status == 408) NotReady(why) else Refused(status, why)
            }
        } catch (e: IOException) {
            ensureActive()   // hanging up because of a cancellation isn't a network problem
            throw e
        } finally {
            hangUp.cancel()
            open -= c
        }
    }

    private fun <T> answer(c: HttpURLConnection, read: (JSONObject) -> T): T = try {
        read(JSONObject(c.inputStream.bufferedReader().use { it.readText() }))
    } catch (e: JSONException) { throw IOException(e) }

    private fun sentence(c: HttpURLConnection): String? = try {
        c.errorStream?.bufferedReader()?.use { JSONObject(it.readText()).text("error") }
    } catch (_: JSONException) { null } catch (_: IOException) { null }

    companion object {
        private const val CONNECT_MS = 8_000L
        private const val ANSWER_MS = 30_000L
        /** The Mac sends at least a comment every 15 s. */
        const val SILENCE_MS = 40_000L
    }
}

private const val JSON = "application/json"
private const val WAV = "audio/wav"
