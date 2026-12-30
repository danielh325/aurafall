package local.aurafall.phone

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.io.IOException
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MacTest {
    private val requests = mutableListOf<HttpExchange>()
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { executor = Executors.newCachedThreadPool() }
    private val mac by lazy { Mac("http://127.0.0.1:${server.address.port}", "secret") }

    private fun serve(answer: (HttpExchange) -> Unit) {
        server.createContext("/") { synchronized(requests) { requests += it }; it.requestBody.readAllBytes(); answer(it); it.close() }
        server.start()
    }
    private fun HttpExchange.answer(status: Int, body: String) { sendResponseHeaders(status, body.length.toLong()); responseBody.write(body.toByteArray()) }

    @After fun tearDown() = server.stop(0)

    @Test fun `a wake signal contains no recording and an expired stream falls back once`() = runBlocking {
        serve {
            when (it.requestURI.path) {
                "/v1/called" -> it.answer(200, """{"status":"mac"}""")
                "/v1/audio" -> it.sendResponseHeaders(204, -1)
                else -> if (it.requestHeaders.containsKey("X-Offset")) it.answer(409, """{"error":"Missing"}""")
                        else it.answer(200, """{"status":"accepted"}""")
            }
        }
        assertEquals(Call.MAC, mac.called())
        assertEquals("0", requests.single().requestHeaders.getFirst("Content-Length"))
        assertEquals("1", requests.single().requestHeaders.getFirst("X-Answers"))
        val live = LiveAudio(this, mac, Request.AUTO)
        val end = EndOfSpeech(20.0, warmUp = 0)
        val frame = ByteArray(FRAME_SAMPLES * 2)
        repeat(8) {
            end.hear(800.0)
            live.write(frame, end)
        }
        withTimeout(3000) { while (synchronized(requests) { requests.size } < 2) delay(10) }
        assertEquals("/v1/audio", requests.last().requestURI.path)
        repeat(EndOfSpeech.PAUSE_MS / FRAME_MS) {
            end.hear(20.0)
            live.write(frame, end)
            delay(10)
        }
        val request = live.finish(ByteArray(28 * frame.size), null, isLocked = true)   // Talk on the lock screen
        assertEquals(14 * frame.size, request.uploaded)
        assertEquals("accepted", mac.say(request, 2000).status)
        val final = requests.takeLast(2)
        assertEquals(listOf("audio/x-jarvis-pcm", "audio/wav"), final.map { it.requestHeaders.getFirst("Content-Type") })
        assertTrue(final.all { it.requestHeaders.getFirst("X-Locked") == "1" && !it.requestHeaders.containsKey("X-By-Itself") })
        assertTrue(requests.drop(1).all { it.requestHeaders.getFirst("X-Request-ID") == request.id })
    }

    @Test fun `reads aloud for the Mac`() = runBlocking {
        serve {
            when (it.requestURI.path) {
                "/v1/voice" -> it.answer(200, """{"status":"ready","isUsed":true,"mandarin":true,"isKnown":false}""")
                "/v1/voice/begin" -> it.answer(200, """{"status":"ready","id":"t1","lessons":1,"sentences":[{"text":"Go back.","size":"short"},{"text":"Zoom in.","size":"short"}]}""")
                "/v1/voice/learn" -> it.answer(200, """{"status":"again","which":[0]}""")
                else -> if (it.requestHeaders.getFirst("X-Index") == "0") it.answer(200, """{"status":"again","why":"words"}""") else it.answer(200, """{"status":"ok","now":true,"before":false}""")
            }
        }
        assertEquals(VoiceState(isReady = true, isUsed = true, mandarin = true, isKnown = false), mac.voice())
        val all = mac.beginVoice(mandarin = true)!!
        assertEquals(VoiceLessons("t1", listOf("Go back.", "Zoom in."), 1), all)
        assertEquals("words", mac.readAloud(all.id, 0, ByteArray(100)).why)
        assertEquals(ReadAloud(null, now = true, before = false), mac.readAloud(all.id, 1, ByteArray(100)))
        assertEquals(VoiceLearned(listOf(0), false), mac.learnVoice(all.id))
        assertTrue(requests.drop(2).all { it.requestHeaders.getFirst("X-Training") == "t1" })
    }

    @Test fun `tries again with the same id until the Mac answers`() = runBlocking {
        serve { if (requests.size < 3) it.close() else it.answer(200, """{"status":"accepted","heard":"open chrome"}""") }
        val request = Request.typed("open chrome")
        val answer = untilAnswered(120_000, System::currentTimeMillis, { delay(1) }) { left -> mac.say(request, left) }
        assertEquals(Answer("accepted", "open chrome"), answer)
        assertEquals(List(3) { request.id }, requests.map { it.requestHeaders.getFirst("X-Request-ID") })
        val headers = requests.last().requestHeaders
        assertEquals("Bearer secret", headers.getFirst("Authorization"))
        assertEquals("1", headers.getFirst("X-Aurafall"))
        assertNull(headers.getFirst("Origin"))
    }

    @Test fun `lets the Mac listen again to what may have been the name`() = runBlocking {
        serve { it.answer(200, """{"status":"yes"}""") }
        assertEquals("yes", mac.isName(ByteArray(64_000)))
        val asked = requests.single()
        assertEquals("/v1/wake", asked.requestURI.path)
        assertEquals(listOf("1", "1", "audio/wav", "64044"), listOf("X-Nearly", "X-Answers", "Content-Type", "Content-Length").map { asked.requestHeaders.getFirst(it) })
    }

    @Test fun `asks whose words it hears over a reply`() = runBlocking {
        serve { it.answer(200, """{"theirs":true}""") }
        assertEquals(true, mac.isTheirs("s1", ByteArray(3_200), isSure = true, isNamed = false, lang = Request.AUTO))
        val asked = requests.single()
        assertEquals("/v1/overheard", asked.requestURI.path)
        assertEquals(listOf("s1", "1", "0", "audio/x-jarvis-pcm", "3200"), listOf("X-Speech", "X-Sure", "X-Named", "Content-Type", "Content-Length").map { asked.requestHeaders.getFirst(it) })
    }

    @Test fun `hears which sentence begins, if it asks`() = runBlocking {
        fun part(kind: Int, body: ByteArray) = ByteBuffer.allocate(5 + body.size).put(kind.toByte()).putInt(body.size).put(body).array()
        serve {
            it.sendResponseHeaders(200, 0)
            it.responseBody.write(part(3, "你好。".toByteArray()) + part(1, ByteArray(4)) + part(3, "Hi.".toByteArray()) + part(1, ByteArray(2)) + part(0, ByteArray(0)))
        }
        val got = mutableListOf<Any>()
        assertEquals("", mac.speechParts("x", 0, { got += it }) { got += it.size })
        assertEquals(listOf("你好。", 4, "Hi.", 2), got)
        mac.speechParts("x", 0) { }
        assertEquals(listOf("1", null), requests.map { it.requestHeaders.getFirst("X-Says") })
    }

    @Test fun `scrolls once, and says why not`() = runBlocking {
        serve { if (requests.size == 1) it.answer(200, """{"way":"direct"}""") else it.answer(409, """{"error":"Somebody is using your Mac right now."}""") }
        assertEquals("direct", mac.scroll("view", 7, -600))
        assertEquals(409, assertThrows(Refused::class.java) { runBlocking { mac.scroll("view", 8, 600) } }.status)
        assertEquals(listOf("/v1/scroll" to "view", "/v1/scroll" to "view"), requests.map { it.requestURI.path to it.requestHeaders.getFirst("X-Live") })
    }

    /** Speaks, pauses and returns how long the pause may last once the Mac has had its say. */
    private suspend fun kotlinx.coroutines.CoroutineScope.patience(answer: (HttpExchange) -> Unit): Int {
        serve { if (it.requestURI.path == "/v1/audio") it.sendResponseHeaders(204, -1) else answer(it) }
        val live = LiveAudio(this, mac, Request.AUTO)
        val end = EndOfSpeech(20.0, warmUp = 0)
        val frame = ByteArray(FRAME_SAMPLES * 2)
        repeat(10) { end.hear(800.0); live.write(frame, end) }
        delay(100)
        assertEquals(EndOfSpeech.UNSURE_MS, live.patience)   // nobody knows yet
        repeat(8) { end.hear(20.0); live.write(frame, end); delay(10) }
        withTimeout(3000) { while (synchronized(requests) { requests.none { it.requestURI.path == "/v1/audio/whole" } }) delay(10) }
        delay(150)
        val asked = requests.last { it.requestURI.path == "/v1/audio/whole" }.requestHeaders
        assertEquals("${(10 + 6) * frame.size}", asked.getFirst("X-Offset"))
        val patience = live.patience
        // They go on, so what was judged is over.
        repeat(3) { end.hear(800.0); live.write(frame, end) }
        if (mac.judges) assertEquals(EndOfSpeech.UNSURE_MS, live.patience)
        live.close()
        return patience
    }
    @Test fun `a whole sentence ends soon`() = runBlocking { assertEquals(EndOfSpeech.PAUSE_MS, patience { it.answer(200, """{"whole":true}""") }) }
    @Test fun `an unfinished one gets more time`() = runBlocking { assertEquals(EndOfSpeech.THINKS_MS, patience { it.answer(200, """{"whole":false}""") }) }
    @Test fun `without an answer it waits a little longer, to be safe`() = runBlocking { assertEquals(EndOfSpeech.UNSURE_MS, patience { it.answer(503, """{"error":"Not ready"}""") }) }
    @Test fun `an older Mac is as quick as before`() = runBlocking {
        assertEquals(EndOfSpeech.PAUSE_MS, patience { it.answer(404, """{"error":"There is nothing here."}""") })
        assertEquals(false, mac.judges)
    }

    @Test fun `says which language it is in, and the same again when tried again`() = runBlocking {
        serve { if (requests.size < 3) it.close() else it.answer(200, """{"status":"accepted"}""") }
        for (request in listOf(Request.typed("打开浏览器", "zh"), Request.spoken(ByteArray(320), null, "zh"), Request.typed("开 Chrome", Request.AUTO), Request.typed("open chrome"))) {
            untilAnswered(120_000, System::currentTimeMillis, { delay(1) }) { left -> mac.say(request, left) }
        }
        assertEquals(listOf("zh", "zh", "zh", "zh", "auto", "en"), requests.map { it.requestHeaders.getFirst("X-Language") })
    }

    @Test fun `says how long ago it was spoken, anew for every try`() = runBlocking {
        serve { if (requests.size < 2) it.close() else it.answer(200, """{"status":"mac","heard":"open notes"}""") }
        val request = Request.spoken(ByteArray(320), null, byItself = ByItself(null), saidAt = System.currentTimeMillis() - 1_000)
        val answer = untilAnswered(120_000, System::currentTimeMillis, { delay(300) }) { left -> mac.say(request, left) }
        assertEquals(Answer("mac", "open notes"), answer)
        val ago = requests.map { it.requestHeaders.getFirst("X-Spoken-Ago").toLong() }
        assertTrue("$ago", ago[0] >= 1_000 && ago[1] >= ago[0] + 300 && ago[1] < 20_000)
        assertEquals(listOf("1", "1"), requests.map { it.requestHeaders.getFirst("X-By-Itself") })
        mac.say(Request.typed("open notes"), 5_000)
        mac.say(Request.spoken(ByteArray(320), null), 5_000)   // with the button
        assertTrue(requests.drop(2).all { it.requestHeaders.containsKey("X-Spoken-Ago") })   // a typed yes can be too late as well
        assertTrue(requests.drop(2).none { it.requestHeaders.containsKey("X-By-Itself") || it.requestHeaders.containsKey("X-Locked") })
    }

    @Test fun `acknowledges a spoken agent alert without submitting a voice request`() = runBlocking {
        serve { it.sendResponseHeaders(204, -1); it.close() }
        val id = "020da63d-81bb-4dd4-8f67-b8df913e6b86"
        mac.acknowledgeAgentAlert(id)
        val request = requests.single()
        assertEquals("/v1/agent-alert/ack", request.requestURI.path)
        assertEquals("POST", request.requestMethod)
        assertEquals("Bearer secret", request.requestHeaders.getFirst("Authorization"))
    }

    @Test fun `gives up after two minutes`() = runBlocking {
        var now = 0L
        var tries = 0
        assertNull(untilAnswered(120_000, { now }, { now += it }) { left ->
            assertTrue(left in 1..120_000)
            tries++
            now += 1_000
            throw IOException("no network")
        })
        assertEquals(120_000.0, now.toDouble(), 1_000.0)
        assertTrue("$tries", tries in 10..30)
    }

    @Test fun `is only sent while the Mac still knows whether it has done it`() {
        val request = Request.typed("send it")
        val now = System.currentTimeMillis()
        assertEquals(120_000, request.timeLeft(now))
        assertTrue(request.timeLeft(now + 500_000) in 60_000..70_000)
        assertEquals(0, request.timeLeft(now + 580_000))
    }

    @Test fun `a refusal isn't tried again and carries the Mac's sentence, but 502 is no answer`() {
        serve { if (it.requestURI.path == "/v1/stop") it.answer(502, "Bad Gateway") else it.answer(409, """{"error":"That is no longer waiting."}""") }
        val refused = assertThrows(Refused::class.java) {
            runBlocking { untilAnswered(5_000, System::currentTimeMillis, { delay(it) }) { mac.confirm("c", true, it) } }
        }
        assertEquals(409 to "That is no longer waiting.", refused.status to refused.message)
        assertEquals(1, requests.size)
        assertEquals("${BuildConfig.NAME} isn't open on your Mac.", assertThrows(NotReady::class.java) { runBlocking { mac.stop(1_000) } }.message)
    }

    @Test fun `passes on why the Mac isn't ready yet`() {
        serve { it.answer(503, """{"error":"Your Mac is still getting ready."}""") }
        assertEquals("Your Mac is still getting ready.", assertThrows(NotReady::class.java) { runBlocking { mac.stop(1_000) } }.message)
    }

    @Test fun `hears a reply as it is made, and after a break goes on where it was`() = runBlocking {
        fun part(kind: Int, sound: ByteArray) = ByteBuffer.allocate(5 + sound.size).put(kind.toByte()).putInt(sound.size).put(sound).array()
        val sound = ByteArray(6) { it.toByte() }
        serve {
            val from = it.requestHeaders.getFirst("X-From").toInt()
            it.sendResponseHeaders(200, 0)
            if (requests.size == 1) it.responseBody.write(part(1, sound.copyOf(4)) + part(1, sound).copyOf(7))   // breaks off in the middle of a part
            else it.responseBody.write(part(1, sound.copyOfRange(from, 6)) + part(0, "Bye.".toByteArray()))
        }
        var heard = ByteArray(0)
        val rest = untilAnswered(5_000, System::currentTimeMillis, { delay(1) }) { mac.speechParts("x", heard.size) { heard += it } }
        assertEquals("Bye.", rest)
        assertArrayEquals(sound, heard)
        assertEquals(listOf("0", "4"), requests.map { it.requestHeaders.getFirst("X-From") })
        assertEquals("/v1/speech/x/parts", requests.last().requestURI.path)
    }

    @Test fun `follows the events and ignores comments`() = runBlocking {
        serve {
            it.sendResponseHeaders(200, 0)
            it.responseBody.write(": hello\n\nevent: state\ndata: {\"seq\":1,\"phase\":\"idle\"}\n\n: still here\n\nevent: state\ndata: {\"seq\":2,\"phase\":\"thinking\"}\n\n".toByteArray())
        }
        var signs = 0
        assertEquals(listOf(1L to "idle", 2L to "thinking"), mac.events { signs++ }.take(2).toList().map { it.seq to it.phase })
        assertTrue(signs >= 6)
    }

    @Test fun `stops waiting at once when cancelled or the network is gone`() = runBlocking {
        serve { Thread.sleep(3_000) }
        withTimeout(2_000) {
            val events = launch { mac.events { }.collect { } }
            delay(300)
            events.cancelAndJoin()
            val stop = async { try { mac.stop(30_000); "answered" } catch (_: IOException) { "no answer" } }
            delay(300)
            mac.hangUp()
            assertEquals("no answer", stop.await())
        }
    }
}

class WatchTest {
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { executor = Executors.newCachedThreadPool() }
    private val mac by lazy { Mac("http://127.0.0.1:${server.address.port}", "secret") }
    @After fun tearDown() = server.stop(0)

    @Test fun `asks for the next picture with the tag of the last, over one connection`() = runBlocking {
        val seen = mutableListOf<Triple<String?, String?, Int>>()
        server.createContext("/v1/screen") { e ->
            seen += Triple(e.requestHeaders.getFirst("X-Live"), e.requestHeaders.getFirst("If-None-Match"), e.remoteAddress.port)
            when (seen.size) {
                1, 3 -> { e.responseHeaders.add("ETag", "t${seen.size}"); if (seen.size == 3) e.responseHeaders.add("X-Scroll", "12"); e.sendResponseHeaders(200, 3); e.responseBody.write(byteArrayOf(1, 2, seen.size.toByte())) }
                2 -> e.sendResponseHeaders(204, -1)
                4 -> """{"error":"Somebody at your Mac ended this."}""".let { e.sendResponseHeaders(409, it.length.toLong()); e.responseBody.write(it.toByteArray()) }
                else -> """{"error":"Your Mac is locked"}""".let { e.sendResponseHeaders(503, it.length.toLong()); e.responseBody.write(it.toByteArray()) }
            }
            e.close()
        }
        server.start()
        val first = mac.watch("view", null)!!
        assertEquals("t1", first.tag)
        assertEquals(3, first.file.size)
        assertNull(mac.watch("view", first.tag))
        assertNull(first.scroll)
        assertEquals("t3" to 12, mac.watch("view", first.tag)!!.let { it.tag to it.scroll })
        assertEquals("Somebody at your Mac ended this.", assertThrows(Refused::class.java) { runBlocking { mac.watch("view", "t3") } }.message)
        assertEquals("Your Mac is locked", assertThrows(NotReady::class.java) { runBlocking { mac.watch("view", "t3") } }.why)
        assertEquals(listOf(null, "t1", "t1", "t3", "t3"), seen.map { it.second })
        assertTrue(seen.all { it.first == "view" })
        assertEquals(1, seen.take(4).map { it.third }.distinct().size)
    }
}
