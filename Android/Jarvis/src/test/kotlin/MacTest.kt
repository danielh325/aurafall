package local.aurafall.phone

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.io.IOException
import java.net.InetSocketAddress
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

    @Test fun `says which language it is in, and the same again when tried again`() = runBlocking {
        serve { if (requests.size < 3) it.close() else it.answer(200, """{"status":"accepted"}""") }
        for (request in listOf(Request.typed("打开浏览器", Lang.ZH), Request.spoken(ByteArray(320), null, Lang.ZH), Request.typed("open chrome"))) {
            untilAnswered(120_000, System::currentTimeMillis, { delay(1) }) { left -> mac.say(request, left) }
        }
        assertEquals(listOf("zh", "zh", "zh", "zh", "en"), requests.map { it.requestHeaders.getFirst("X-Language") })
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
                1, 3 -> { e.responseHeaders.add("ETag", "t${seen.size}"); e.sendResponseHeaders(200, 3); e.responseBody.write(byteArrayOf(1, 2, seen.size.toByte())) }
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
        assertEquals("t3", mac.watch("view", first.tag)!!.tag)
        assertEquals("Somebody at your Mac ended this.", assertThrows(Refused::class.java) { runBlocking { mac.watch("view", "t3") } }.message)
        assertEquals("Your Mac is locked", assertThrows(NotReady::class.java) { runBlocking { mac.watch("view", "t3") } }.why)
        assertEquals(listOf(null, "t1", "t1", "t3", "t3"), seen.map { it.second })
        assertTrue(seen.all { it.first == "view" })
        assertEquals(1, seen.take(4).map { it.third }.distinct().size)
    }
}
