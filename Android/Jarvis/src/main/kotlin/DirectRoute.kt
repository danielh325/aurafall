package local.aurafall.phone

import computer.iroh.BiStream
import computer.iroh.Connection
import computer.iroh.Endpoint
import computer.iroh.EndpointOptions
import computer.iroh.EndpointTicket
import computer.iroh.IrohException
import computer.iroh.RecvStream
import computer.iroh.presetN0
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * To the Mac without Tailscale: iroh finds a way to it by its key, which is in the [ticket], and proves with [key] that this is the phone the Mac knows.
 * One encrypted connection carries everything, each request on a stream of its own. It is made when it is first needed.
 */
class DirectRoute(private val ticket: String, private val key: ByteArray) : Route {
    override val isDirect = true
    private val turn = Mutex()
    private var endpoint: Endpoint? = null
    @Volatile private var connection: Connection? = null
    /** How often the phone has moved to another network, which the library may not have noticed. */
    private val moves = MutableStateFlow(0)
    private var knownMoves = 0

    override suspend fun isThere() = try { connect(); true } catch (_: NoWay) { false }

    /** Waiting for somebody else's try counts as well. */
    private suspend fun connect(end: Long = System.nanoTime() + CONNECT_MS * 1_000_000): Connection = turn.withLock {
        connection?.takeIf { it.closeReason() == null }?.let { return it }
        try {
            val mac = EndpointTicket.fromString(ticket).endpointAddr()
            while (true) {
                val left = (end - System.nanoTime()) / 1_000_000
                if (left <= 0) throw NoWay("The Mac didn't answer")
                val isFresh = endpoint == null
                val from = endpoint ?: Endpoint.bind(EndpointOptions(preset = presetN0(), secretKey = key)).also { endpoint = it }
                val seen = moves.value
                if (!isFresh && seen != knownMoves) from.networkChange()
                knownMoves = seen
                val new = withTimeoutOrNull(if (isFresh) left else minOf(left, STALE_MS)) { hurried(seen) { from.connect(mac, PROTOCOL) } }
                if (new != null) {
                    connection = new
                    return new
                }
                renew()   // after a while without any network, the library doesn't find its way back by itself
            }
            @Suppress("UNREACHABLE_CODE") throw NoWay("")
        } catch (e: IrohException) { throw NoWay(e.message ?: "$e") }
    }

    /** Null if the phone moves to another network and [work] still isn't done a moment later: what began on the old one mostly leads nowhere. */
    private suspend fun <T : Any> hurried(seen: Int, work: suspend () -> T): T? = coroutineScope {
        val result = async { work() }
        val hurry = launch {
            moves.first { it != seen }
            delay(HURRY_MS)
            result.cancel()
        }
        try { result.await() } catch (e: CancellationException) {
            currentCoroutineContext().ensureActive()
            null
        } finally { hurry.cancel() }
    }

    override fun hangUp() {
        moves.value++
        drop(connection)
    }

    private fun drop(gone: Connection?) {
        if (gone == null) return
        if (connection === gone) connection = null
        try { gone.close(0, ByteArray(0)) } catch (_: IrohException) { }
    }

    override suspend fun rest(): Unit = turn.withLock {
        drop(connection)
        renew()
    }

    private suspend fun renew() {
        val old = endpoint ?: return
        endpoint = null
        try { withTimeoutOrNull(1_000) { old.shutdown() } } catch (_: IrohException) { }
    }

    override suspend fun <T> send(out: Outgoing, read: (Reply) -> T): T {
        val connection = connect()
        // A connection that has died unnoticed takes no new stream, or nothing comes back on it.
        val stream = try { withTimeoutOrNull(OPEN_MS) { connection.openBi() } } catch (_: IrohException) { null }
        if (stream == null) {
            drop(connection)
            throw IOException("The connection broke off")
        }
        var isDone = false
        try {
            val result = talk(stream, out, read)
            isDone = true
            return result
        } catch (e: IrohException) { throw IOException(e.message, e) } catch (e: InterruptedIOException) {
            if (out.left >= SURE_MS) drop(connection)   // nothing in all that time
            throw e
        } finally {
            withContext(NonCancellable) {
                try {
                    if (isDone) stream.send().finish() else stream.send().reset(0u)
                    stream.recv().stop(0u)
                } catch (_: IrohException) { }   // it is over anyway
            }
        }
    }

    private suspend fun <T> talk(stream: BiStream, out: Outgoing, read: (Reply) -> T): T = coroutineScope {
        val small = if (out.method == "POST") out.smaller() else null
        val body = small?.second ?: out.body
        val headers = out.headers + out.late() + listOfNotNull("X-Sound" to "adpcm", small?.let { "Content-Type" to it.first }, "Content-Length" to "${body.size}")
        val head = "${out.method} ${out.path} HTTP/1.1\r\n" + headers.entries.joinToString("") { "${it.key}: ${it.value}\r\n" } + "\r\n"
        try { withTimeout(out.left) { stream.send().writeAll(head.toByteArray() + body) } } catch (_: TimeoutCancellationException) {
            currentCoroutineContext().ensureActive()
            throw InterruptedIOException("Couldn't send that in time")
        }
        val reports = Channel<ByteArray>(Channel.UNLIMITED)
        val reporting = launch { try { for (bytes in reports) stream.send().writeAll(bytes) } catch (_: IrohException) { } }   // reading notices it too
        try {
            runInterruptible(Dispatchers.IO) {
                val input = StreamInput(stream.recv(), out.left.coerceIn(1, Mac.SILENCE_MS)).buffered(1 shl 16)
                val lines = head(input)
                val status = lines.first().split(' ').getOrNull(1)?.toIntOrNull() ?: throw IOException("Not an answer")
                val known = lines.drop(1).associate { it.substringBefore(':').trim().lowercase() to it.substringAfter(':').trim() }
                read(Reply(status, input, { known[it.lowercase()] }) { reports.trySend(it) })
            }
        } finally { reporting.cancel() }
    }

    private fun head(input: InputStream): List<String> {
        val text = StringBuilder()
        while (!text.endsWith("\r\n\r\n")) {
            val byte = input.read()
            if (byte < 0 || text.length > MAX_HEAD) throw IOException("The answer broke off")
            text.append(byte.toChar())
        }
        return text.trim().split("\r\n")
    }

    /** What comes on a stream, for code that waits for it on its thread. Interrupting the thread ends the wait. */
    private class StreamInput(private val from: RecvStream, private val patience: Long) : InputStream() {
        private val one = ByteArray(1)
        override fun read(): Int = if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            val data = try { runBlocking { withTimeoutOrNull(patience) { from.read(length.toUInt()) } } } catch (e: IrohException) { throw IOException(e.message, e) }
                ?: throw InterruptedIOException("Nothing came")
            if (data.isEmpty()) return -1
            data.copyInto(buffer, offset)
            return data.size
        }
    }

    companion object {
        private val PROTOCOL = "aurafall-phone/1".toByteArray()
        private const val CONNECT_MS = 12_000L
        /** What has worked before gets this long to work again. */
        private const val STALE_MS = 4_000L
        private const val HURRY_MS = 1_200L
        private const val OPEN_MS = 4_000L
        /** A request that had this long and got nothing means that the connection is dead. */
        private const val SURE_MS = 10_000L
        private const val MAX_HEAD = 16_384
    }
}
