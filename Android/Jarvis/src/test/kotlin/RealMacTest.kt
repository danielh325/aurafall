package local.aurafall.phone

import java.io.File
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The app's own network code against the real Mac server, which `AURAFALL_E2E=1 swift test --filter e2eAndroidApp` starts. */
class RealMacTest {
    @Test fun `understands the real Mac, and the real Mac understands it`() = runBlocking {
        val address = System.getenv("AURAFALL_MAC").orEmpty()
        val code = System.getenv("AURAFALL_CODE").orEmpty()
        assumeTrue(address.isNotEmpty())

        val (token, name) = Mac(address).pair(code, "Test phone")
        assertTrue(!name.isNullOrEmpty())
        assertEquals(403, assertThrows(Refused::class.java) { runBlocking { Mac(address).pair(code, "Thief") } }.status)

        val mac = Mac(address, token)
        val narrator = Narrator()
        val said = Channel<Line>(Channel.UNLIMITED)
        var state: MacState? = null
        val events = launch { mac.events { }.collect { state = it; narrator.next(it)?.let { line -> said.send(line) } } }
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

        // Typed, sent twice, done once, and answered with the Mac's own recording.
        val poem = Request.typed("Write a short poem about the rain.")
        assertEquals("Write a short poem about the rain.", ask(poem))
        assertEquals("accepted", mac.say(poem, 60_000).status)
        val reply = next()
        assertEquals("I wrote a short poem about the rain and put it in Notes.", reply.text)
        val recording = mac.speech(reply.speech!!)
        assertEquals("RIFF", String(recording, 0, 4))
        assertTrue("${recording.size}", recording.size > 50_000)
        delay(2_000)
        assertNull(said.tryReceive().getOrNull())

        // Spoken, and only done after a yes.
        assertTrue(ask(Request.spoken(speech("Tell Sam I'm running late"), null)).orEmpty().contains("Sam"))
        assertEquals("Send “Running late, start without me” to Sam? Say yes or no.", next().text)
        mac.confirm(state!!.confirm!!.id, true, 10_000)
        assertEquals("I told Sam you're running late.", next().text)

        // A question, and its answer.
        ask(Request.typed("Open the report"))
        assertEquals("There are two reports. The one from May or the one from June?", next().text)
        ask(Request.typed("June"))
        assertEquals("I opened the report. You said: June", next().text)

        // Stopped.
        ask(Request.typed("Something slow"))
        until { it.isWorking }
        mac.stop(10_000)
        until { it.phase == "idle" }

        events.cancel()
        mac.unpair()
        // Not with a POST: Java on a computer can't read a 401 to one that was streamed, Android can.
        assertEquals(401, assertThrows(Refused::class.java) { runBlocking { mac.events { }.collect { } } }.status)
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
