package local.aurafall.phone

import computer.iroh.SecretKey
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The app's own network code against the real Mac server, which `AURAFALL_E2E=1 swift test --filter e2eAndroidApp` starts. */
class RealMacTest {
    @Test fun `understands the real Mac, and the real Mac understands it`() {
        val address = System.getenv("AURAFALL_MAC").orEmpty()
        assumeTrue(address.isNotEmpty())
        converse(System.getenv("AURAFALL_CODE").orEmpty()) { HttpRoute(address) }
    }

    @Test fun `and without Tailscale`() {
        val link = PairingLink.find(System.getenv("AURAFALL_LINK").orEmpty())
        assumeTrue(link?.ticket != null)
        val key = SecretKey.generate().toBytes()
        Request.compress = ::aacOnThisComputer
        converse(link!!.code) { DirectRoute(link.ticket!!, if (it) key else SecretKey.generate().toBytes()) }
    }

    /** [route] makes a way to the Mac for this phone, or for another one. */
    private fun converse(code: String, route: (isOurs: Boolean) -> Route) = runBlocking {
        val ours = route(true)
        val welcome = Mac(ours).pair(code, "Test phone")
        assertTrue(!welcome.name.isNullOrEmpty())
        val thief = Mac(route(false))
        assertEquals(403, assertThrows(Refused::class.java) { runBlocking { thief.pair(code, "Thief") } }.status)
        thief.rest()

        val mac = Mac(ours, welcome.token)
        val narrator = Narrator()
        val said = Channel<Line>(Channel.UNLIMITED)
        var state: MacState? = null
        fun follow() = launch { try { mac.events { }.collect { state = it; narrator.next(it)?.let { line -> said.send(line) } } } catch (_: IOException) { } }
        var events = follow()
        suspend fun until(isSo: (MacState) -> Boolean) = withTimeout(30_000) { while (state?.let(isSo) != true) delay(20) }
        suspend fun next() = withTimeout(30_000) { said.receive() }
        suspend fun ask(request: Request): String? {
            narrator.sent()
            val answer = mac.say(request, 60_000)
            assertEquals("accepted", answer.status)
            narrator.accepted(answer.heard)?.let { said.send(it) }
            return answer.heard
        }
        until { it.phase == "idle" }

        // Whether the voice can be trained: the page of the training waits for this.
        withTimeout(5_000) { mac.voice() }
        assertEquals(409, assertThrows(Refused::class.java) { runBlocking { mac.readAloud("none", 0, ByteArray(64_000)) } }.status)

        // Typed, sent twice, done once, and answered with the Mac's own recording.
        val poem = Request.typed("Write a short poem about the rain.")
        assertEquals("Write a short poem about the rain.", ask(poem))
        assertEquals("accepted", mac.say(poem, 60_000).status)
        val reply = next()
        assertEquals("I wrote a short poem about the rain and put it in Notes.", reply.text)
        val recording = mac.speech(reply.speech!!)
        assertEquals("RIFF", String(recording, 0, 4))
        assertTrue("${recording.size}", recording.size > 50_000)
        var parts = ByteArray(0)
        assertEquals("", mac.speechParts(reply.speech, 0) { parts += it })
        if (mac.isDirect) assertEquals(recording.size - 44, parts.size) else assertArrayEquals(recording.copyOfRange(44, recording.size), parts)
        var end = ByteArray(0)
        mac.speechParts(reply.speech, 40_000) { end += it }
        if (mac.isDirect) assertEquals(parts.size - 40_000, end.size) else assertArrayEquals(parts.copyOfRange(40_000, parts.size), end)
        assertEquals(404, assertThrows(Refused::class.java) { runBlocking { mac.speechParts("gone", 0) { } } }.status)
        delay(2_000)
        assertNull(said.tryReceive().getOrNull())

        // Spoken, and only done after a yes.
        assertTrue(ask(Request.spoken(speech("Tell Sam I'm running late"), null)).orEmpty().contains("Sam"))
        assertEquals("Send “Running late, start without me” to Sam? Say yes or no.", next().text)
        // Not after one spoken into a locked phone, nor after one typed before the question came up. It goes on waiting.
        val yes = speech("Yes, send it")
        delay(2_000)   // so that the recording begins after the question
        assertEquals("locked", mac.say(Request("audio/wav", wav(yes), isLocked = true), 60_000).status)
        val early = Request.typed("Yes")
        assertEquals("nothing", mac.say(Request(early.type, early.body, saidAt = System.currentTimeMillis() - 60_000), 60_000).status)
        mac.confirm(state!!.confirm!!.id, true, 10_000)
        assertEquals("I told Sam you're running late.", next().text)

        // A question, and its answer.
        ask(Request.typed("Open the report"))
        assertEquals("There are two reports. The one from May or the one from June?", next().text)
        ask(Request.typed("June"))
        assertEquals("I opened the report. You said: June", next().text)

        if (mac.isDirect) {
            // The screen as video, words meanwhile, and the end when somebody there stops it.
            val frames = Channel<Frame>(Channel.UNLIMITED)
            val view = UUID.randomUUID().toString()
            val film = async(Dispatchers.IO + SupervisorJob()) { mac.film(view) { frame, shown -> frames.trySend(frame); shown() } }
            val first = withTimeout(10_000) { frames.receive() }
            assertArrayEquals(byteArrayOf(0, 0, 0, 1, 0x40), first.data.copyOf(5))
            assertEquals(640 to 400, first.width to first.height)
            withTimeout(10_000) { repeat(10) { frames.receive() } }
            ask(Request.typed("Write another poem"))
            assertEquals("I wrote a short poem about the rain and put it in Notes.", next().text)
            // The network goes away: everything breaks off at once, and comes back on a new connection.
            mac.hangUp()
            assertThrows(IOException::class.java) { runBlocking { withTimeout(5_000) { film.await() } } }
            withTimeout(5_000) { events.join() }
            assertEquals("accepted", untilAnswered(20_000, System::currentTimeMillis, { delay(it) }) { mac.say(poem, it) }?.status)
            events = follow()
            until { it.phase == "idle" }
        }

        // Stopped.
        ask(Request.typed("Something slow"))
        until { it.isWorking }
        mac.stop(10_000)
        until { it.phase == "idle" }

        events.cancel()
        mac.unpair()
        // Not with a POST: Java on a computer can't read a 401 to one that was streamed, Android can.
        assertEquals(401, assertThrows(Refused::class.java) { runBlocking { mac.events { }.collect { } } }.status)
        mac.rest()
    }

    /** What Android's encoder makes of a recording. */
    private fun aacOnThisComputer(pcm: ByteArray): ByteArray {
        val plain = File.createTempFile("aurafall", ".wav")
        val small = File.createTempFile("aurafall", ".aac")
        try {
            plain.writeBytes(wav(pcm))
            ProcessBuilder("afconvert", "-f", "adts", "-d", "aac", "-b", "32000", plain.path, small.path).start().waitFor()
            return small.readBytes()
        } finally { plain.delete(); small.delete() }
    }

    /** What the app's microphone would deliver, in the Mac's own voice. */
    private fun speech(text: String): ByteArray {
        val file = File.createTempFile("aurafall", ".wav")
        try {
            ProcessBuilder("say", "-o", file.path, "--data-format=LEI16@16000", text).start().waitFor()
            val bytes = file.readBytes()
            return bytes.copyOfRange(String(bytes, Charsets.ISO_8859_1).indexOf("data") + 8, bytes.size)
        } finally { file.delete() }
    }
}
