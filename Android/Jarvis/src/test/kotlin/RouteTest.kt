package local.aurafall.phone

import java.io.IOException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class RouteTest {
    private class Pretend(override val isDirect: Boolean, var problem: IOException? = null) : Route {
        var sent = 0
        var looks = 0
        override suspend fun <T> send(out: Outgoing, read: (Reply) -> T): T {
            sent++
            problem?.let { throw it }
            return read(Reply(200, "{}".byteInputStream(), { null }))
        }
        override suspend fun isThere(): Boolean { looks++; return problem == null }
        override fun hangUp() { }
    }
    private val out = Outgoing("GET", "/v1/state", emptyMap(), ByteArray(0), 1_000)

    @Test fun `takes Tailscale while there is no direct way, and nobody waits to find out whether there is one again`() = runBlocking {
        var now = 0L
        val direct = Pretend(true)
        val tailscale = Pretend(false)
        val either = EitherRoute(direct, tailscale, this) { now }
        suspend fun ask() = either.send(out) { it.status }
        ask()
        assertEquals(1 to 0, direct.sent to tailscale.sent)
        direct.problem = NoWay("no")
        either.send(out) { assertFalse(either.isDirect) }   // known while the answer still comes, as the state goes on for hours
        ask()
        assertEquals(2 to 2, direct.sent to tailscale.sent)
        now += 61_000
        ask(); ask()
        yield()
        assertEquals(1, direct.looks)   // one look for both
        assertFalse(either.isDirect)
        direct.problem = null
        ask()
        yield()
        assertEquals(1, direct.looks)   // the next one only after a while
        now += 61_000
        ask()
        assertEquals(2 to 6, direct.sent to tailscale.sent)
        yield()
        assertTrue(either.isDirect)
        ask()
        assertEquals(3 to 6, direct.sent to tailscale.sent)
        // Broken off in the middle, the Mac may have got it. Whoever asked tries again, with the same number.
        direct.problem = IOException("broke off")
        assertThrows(IOException::class.java) { runBlocking { ask() } }
        assertEquals(4 to 6, direct.sent to tailscale.sent)
        // Without any network neither is to blame.
        direct.problem = NoWay("no")
        tailscale.problem = IOException("no network")
        assertThrows(IOException::class.java) { runBlocking { ask() } }
        assertTrue(either.isDirect)
        tailscale.problem = null
        ask()
        assertFalse(either.isDirect)
        // On a new one the direct way may work again: it looks at once.
        direct.problem = null
        either.hangUp()
        ask()
        assertEquals(6 to 9, direct.sent to tailscale.sent)
        yield()
        assertTrue(either.isDirect)
    }

    @Test fun `reads a code that leads there without Tailscale`() {
        val ticket = "endpoint" + "ab2".repeat(40)
        assertEquals(PairingLink("", "abcdefgh23", ticket), PairingLink.find("jarvis://pair?link=$ticket&code=abcdefgh23"))
        assertEquals(PairingLink("", "abcdefgh23", ticket), PairingLink.find("Here: aurafall://pair?link=$ticket&code=abcdefgh23 "))
        listOf("jarvis://pair?link=evil.example&code=abcdefgh23", "jarvis://pair?link=$ticket&code=abc", "https://evil.example/?link=$ticket&code=abcdefgh23", "jarvis://pair?link=endpoint&code=abcdefgh23").forEach { assertNull(it, PairingLink.find(it)) }
    }

    /** The same as in `Wave.pack` on the Mac. */
    @Test fun `unpacks the Mac's sound`() {
        fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        assertArrayEquals(bytes("00000b0029006800f00015028c04d9097bfe1fe6bfcd40c460c138c9dcd951eddc045a218034f23e1c427b392c27040da4f47bde57ca7fc21fc0eeca9fdcc7f6270f502574394c41ec3e1d347e1e9804"),
            unpack(bytes("00000001777777f7bf8931442401b9bdbb8942353381da0c")))
        listOf("", "0102", "0000c80011", "0000ff0011").forEach { assertEquals(0, unpack(bytes(it)).size) }
        assertEquals(2, unpack(bytes("01020000")).size)
    }

    @Test fun `each AAC frame says what it is`() {
        val head = adts(200, 16_000).map { it.toInt() and 0xFF }
        assertEquals(listOf(0xFF, 0xF1, 0x60, 0x40, 207 shr 3, (207 and 7 shl 5) or 0x1F, 0xFC), head)
    }
}
