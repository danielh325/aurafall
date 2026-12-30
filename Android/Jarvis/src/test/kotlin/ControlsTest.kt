package local.aurafall.phone

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.util.concurrent.Executors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONException
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ControlsTest {
    private val asked = mutableListOf<String?>()
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { executor = Executors.newCachedThreadPool() }
    private val mac by lazy { Mac("http://127.0.0.1:${server.address.port}", "secret") }
    private var source: () -> Mac? = { mac }
    private val controls by lazy { Controls({ source() }) { "en" } }

    @After fun tearDown() = server.stop(0)

    private fun page(seq: Int, speed: String = "1×") = """{"seq":$seq,"tag":"t$seq","forms":{},"pages":[{"id":"voice","title":"Voice","detail":"x","sections":[{"title":"A","note":"n","rows":[
        {"type":"info","title":"Speed","value":"$speed"},{"type":"note","title":"Nothing yet."},{"type":"hologram","key":"new","title":"From the future"},
        {"type":"item","title":"27 · Tests","detail":"Right away","badge":"Waiting","actions":[]}]}]}]}"""

    /** [answer]: a status and what goes with it. */
    private fun serve(answer: (tag: String?) -> Pair<Int, String?>) {
        server.createContext("/v1/settings") { c: HttpExchange ->
            val tag = c.requestHeaders.getFirst("If-None-Match")
            synchronized(asked) { asked += tag }
            val (status, text) = answer(tag)
            if (status == 204) Thread.sleep(100)   // the Mac waits then
            if (text == null) c.sendResponseHeaders(status, -1) else text.toByteArray().let { c.sendResponseHeaders(status, it.size.toLong()); c.responseBody.write(it) }
            c.close()
        }
        server.start()
    }

    @Test fun `pages are read, and what this app doesn't know is left out`() {
        val read = MacSettings.parse(JSONObject(page(1)))
        val rows = read.pages[0].sections[0].rows
        assertEquals(listOf("info", "note", "item"), rows.map { it.type })
        assertEquals("1×", rows[0].value)
        assertEquals(listOf("Right away", "Waiting"), listOf(rows[2].detail, rows[2].badge))
        for (broken in listOf("{}", """{"seq":1,"tag":"x","pages":[{}]}""")) assertThrows(JSONException::class.java) { MacSettings.parse(JSONObject(broken)) }
    }

    @Test fun `it keeps up with the Mac, and an older answer doesn't replace a newer one`() = runBlocking {
        serve { tag -> when (tag) { null -> 200 to page(5); "t5" -> 200 to page(7, "1.5×"); "t7" -> 200 to page(6, "9×"); else -> 204 to null } }
        val job = launch { controls.follow() }
        withTimeout(5_000) { while (synchronized(asked) { asked.size } < 5) delay(5) }
        job.cancel()
        assertEquals("1.5×", controls.ui.value.settings!!.pages[0].sections[0].rows[0].value)
        assertEquals(listOf(null, "t5", "t7"), synchronized(asked) { asked.take(3) })
        controls.forget()
        assertNull(controls.ui.value.settings)
    }

    @Test fun `an older Mac has none, and is asked only once`() = runBlocking {
        serve { 404 to """{"error":"Not found."}""" }
        withTimeout(5_000) { controls.follow() }
        assertTrue(controls.ui.value.isTooOld && !controls.ui.value.isReachable && controls.ui.value.message == null)
        assertEquals(1, asked.size)
    }

    @Test fun `what was there stays on the screen while the Mac is out of reach`() = runBlocking {
        var isAway = false
        serve { tag -> if (isAway) 503 to null else if (tag == null) 200 to page(1) else { isAway = true; 204 to null } }
        val job = launch { controls.follow() }
        withTimeout(5_000) { while (controls.ui.value.settings == null) delay(5); while (controls.ui.value.isReachable) delay(5) }
        assertEquals(1, controls.ui.value.settings!!.pages.size)
        isAway = false
        withTimeout(5_000) { while (!controls.ui.value.isReachable) delay(5) }
        job.cancel()
    }
}
