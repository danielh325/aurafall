package local.aurafall.phone

import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What goes to the Mac. [left] is how long an answer may take, in ms. */
class Outgoing(
    val method: String, val path: String, val headers: Map<String, String>, val body: ByteArray, val left: Long, val isKept: Boolean = false,
    /** The same body in less space, with its type, for where that counts. Null if this phone can't do it. */
    val smaller: () -> Pair<String, ByteArray>? = { null },
    /** More headers, worked out at the last moment, when there is a connection. */
    val late: () -> Map<String, String> = { emptyMap() },
)

/** The Mac's answer. Reading [body] holds the thread until something comes. */
class Reply(val status: Int, val body: InputStream, private val headers: (String) -> String?, private val answer: ((ByteArray) -> Unit)? = null) {
    fun header(name: String): String? = headers(name)
    /** Reports back while the answer is still coming. Only a direct link can do that. */
    fun report(bytes: ByteArray) { answer?.invoke(bytes) }
}

/** A way to the Mac. */
interface Route {
    /** Whether the Mac can be reached this way without Tailscale. Then sound is compressed and the screen is a video. */
    val isDirect: Boolean
    /** Hands over the answer for as long as [read] takes, on a thread that may wait. No answer is an [IOException]. */
    suspend fun <T> send(out: Outgoing, read: (Reply) -> T): T
    /** Whether the Mac can be reached this way now. It may take a while to find out. */
    suspend fun isThere(): Boolean = true
    /** Ends every connection, because the network they were made on is gone. */
    fun hangUp()
    /** Nothing is needed for now. */
    suspend fun rest() {}
}

/** There is no way to the Mac like this at the moment, so nothing has been sent. */
class NoWay(why: String) : IOException(why)

/** Through Tailscale. */
class HttpRoute(private val address: String) : Route {
    override val isDirect = false
    private val open: MutableSet<HttpURLConnection> = ConcurrentHashMap.newKeySet()

    override fun hangUp() = open.forEach { it.disconnect() }

    override suspend fun <T> send(out: Outgoing, read: (Reply) -> T): T = coroutineScope {
        val c = URL(address + out.path).openConnection() as HttpURLConnection
        open += c
        // Always a new connection: a kept one may have died with the last network, and finding that out takes longer than a handshake. Pictures of the
        // screen are the exception, as they follow each other closely.
        var mayStay = false
        val hangUp = launch(start = CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { if (!mayStay) c.disconnect() } }
        try {
            withContext(Dispatchers.IO) {
                c.requestMethod = out.method
                c.instanceFollowRedirects = false   // a redirect could carry the token elsewhere
                c.useCaches = false
                c.connectTimeout = out.left.coerceIn(1, CONNECT_MS).toInt()
                c.readTimeout = out.left.coerceIn(1, Mac.SILENCE_MS).toInt()
                c.setRequestProperty("Accept-Encoding", "identity")
                (out.headers + out.late()).forEach(c::setRequestProperty)
                if (out.method == "POST") {
                    c.doOutput = true
                    c.setFixedLengthStreamingMode(out.body.size)
                    c.outputStream.use { it.write(out.body) }
                }
                val status = c.responseCode
                val body = (if (status in 200..299) c.inputStream else c.errorStream) ?: InputStream.nullInputStream()
                body.use { read(Reply(status, it, c::getHeaderField)) }.also { mayStay = out.isKept && status in 200..299 }
            }
        } catch (e: IOException) {
            ensureActive()   // hanging up because of a cancellation isn't a network problem
            throw e
        } finally {
            hangUp.cancel()
            open -= c
        }
    }

    private companion object { const val CONNECT_MS = 8_000L }
}

/** Directly, and through Tailscale as long as that doesn't work. */
class EitherRoute(private val direct: Route, private val other: Route, private val scope: CoroutineScope, private val now: () -> Long = System::currentTimeMillis) : Route {
    /** Null while the direct way works, as far as anybody knows. */
    @Volatile private var failedAt: Long? = null
    private var look: Job? = null
    override val isDirect get() = failedAt == null

    override suspend fun <T> send(out: Outgoing, read: (Reply) -> T): T {
        val wasDirect = isDirect
        if (wasDirect) {
            try { return direct.send(out, read) } catch (_: NoWay) { }
        } else lookAgain()
        // Only if Tailscale answers: without any network neither is to blame. And as soon as it does, because the state goes on for hours.
        return other.send(out) { if (wasDirect) failedAt = now(); read(it) }
    }

    /** Whether the direct way works again. That can take 12 s, so nobody waits for it. */
    private fun lookAgain() {
        if (look?.isActive == true || now() - (failedAt ?: return) < AGAIN_MS) return
        look = scope.launch { failedAt = if (direct.isThere()) null else now() }
    }

    override fun hangUp() {
        if (!isDirect) failedAt = Long.MIN_VALUE / 2   // on another network it may work again, so the next request looks at once
        direct.hangUp()
        other.hangUp()
    }
    override suspend fun rest() { look?.cancel(); direct.rest(); other.rest() }

    private companion object { const val AGAIN_MS = 60_000L }
}
