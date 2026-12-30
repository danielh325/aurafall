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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ControlsTest {
    private val asked = mutableListOf<Triple<String, JSONObject, String?>>()
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { executor = Executors.newCachedThreadPool() }
    private val mac by lazy { Mac("http://127.0.0.1:${server.address.port}", "secret") }
    private var clock = 0L
    private var isLocked = false
    private val controls by lazy { Controls({ mac }, { "en" }, { "No answer" }, { isLocked }) { clock } }

    @After fun tearDown() = server.stop(0)

    private fun page(seq: Int, speed: Double = 1.0, sounds: Boolean = true) = """{"seq":$seq,"tag":"t$seq","pages":[{"id":"voice","title":"Voice","detail":"x","sections":[{"title":"A","rows":[
        {"type":"slider","key":"speechSpeed","title":"Speed","value":$speed,"enabled":true,"min":0.5,"max":2,"step":0.1,"unit":"×"},
        {"type":"toggle","key":"listeningSounds","title":"Sounds","value":$sounds,"enabled":true},
        {"type":"toggle","key":"listenForName","title":"Name","value":false,"enabled":true,"owner":"on"},
        {"type":"choice","key":"awakeMinutes","title":"For","value":60,"enabled":true,"owner":"always","options":[{"value":60,"title":"1 hour"},{"value":0,"title":"No limit"}]},
        {"type":"hologram","key":"new","title":"From the future"},
        {"type":"item","title":"27 · Tests","detail":"Right away","actions":[{"do":"shortcut.edit","on":"a","title":"Edit","form":"shortcut","was":"w1","values":{"number":27,"kind":"now","place":"app","every":null}},{"do":"shortcut.delete","on":"a","title":"Delete","ask":"Sure?","danger":true}]}
        ]}]}],"forms":{"shortcut":{"title":"Shortcut","save":"Save","fields":[{"key":"number","type":"number","title":"Number","limit":2},{"key":"kind","type":"choice","title":"When","options":[{"value":"now","title":"Now"},{"value":"condition","title":"If"}]},
        {"key":"placeText","type":"text","title":"App","when":{"kind":["condition"],"place":["app"]}},{"key":"message","type":"lines","title":"Words","when":{"sends":[true]}}]}}}"""

    private fun serve(answer: (HttpExchange, JSONObject) -> String?) {
        server.createContext("/") { c ->
            val text = String(c.requestBody.readAllBytes())
            val body = if (text.isEmpty()) JSONObject() else JSONObject(text)
            synchronized(asked) { asked += Triple(c.requestURI.path, body, c.requestHeaders.getFirst("X-Request-ID")) }
            val reply = answer(c, body)
            if (reply == null) c.sendResponseHeaders(204, -1) else reply.toByteArray().let { c.sendResponseHeaders(200, it.size.toLong()); c.responseBody.write(it) }
            c.close()
        }
        server.start()
    }
    private val changes get() = synchronized(asked) { asked.filter { it.first.endsWith("change") } }
    private suspend fun following(work: suspend () -> Unit) = runBlocking {
        val job = launch { controls.follow() }
        withTimeout(5_000) { while (!controls.ui.value.isReachable) delay(5) }
        work()
        job.cancel()
    }
    private fun row(key: String) = controls.ui.value.settings!!.pages[0].sections[0].rows.first { it.key == key }

    @Test fun `pages are read, and what this app doesn't know is left out`() {
        val read = MacSettings.parse(JSONObject(page(1)))
        val rows = read.pages[0].sections[0].rows
        assertEquals(listOf("slider", "toggle", "toggle", "choice", "item"), rows.map { it.type })
        assertEquals("1.2×", rows[0].shown(1.2000000000000002))
        assertEquals("1×", rows[0].shown(1.0))
        assertEquals(1.3, rows[0].snapped(1.2999999523), 0.0)
        assertEquals(2.0, rows[0].snapped(2.4), 0.0)
        assertTrue(rows[2].needsOwner(true) && !rows[2].needsOwner(false) && rows[3].needsOwner(0) && !rows[1].needsOwner(true))
        assertEquals(setOf("number", "kind", "place"), rows[4].deeds[0].values.keys)
        assertTrue(same(60, 60.0) && !same(1, true) && !same("1", 1))
        for (broken in listOf("{}", """{"seq":1,"tag":"x","pages":[{}],"forms":{}}""")) assertThrows(JSONException::class.java) { MacSettings.parse(JSONObject(broken)) }
    }

    @Test fun `a form only asks for what belongs together`() {
        val form = MacSettings.parse(JSONObject(page(1))).forms.getValue("shortcut")
        fun shown(vararg values: Pair<String, Any>) = form.fields.filter { it.isShown(values.toMap()) }.map { it.key }
        assertEquals(listOf("number", "kind"), shown("kind" to "now", "place" to "app"))
        assertEquals(listOf("number", "kind", "placeText"), shown("kind" to "condition", "place" to "app"))
        assertEquals(listOf("number", "kind", "message"), shown("kind" to "condition", "place" to "usage", "sends" to true))
    }

    @Test fun `a change shows at once and stays only if the Mac made it`() = runBlocking {
        serve { c, body ->
            when {
                c.requestURI.path == "/v1/settings" -> if (c.requestHeaders.getFirst("If-None-Match") == null) page(1) else { Thread.sleep(300); null }
                body.getJSONObject("set").has("speechSpeed") -> { Thread.sleep(200); """{"status":"ok","message":null,"page":${page(3, speed = 1.5)}}""" }
                else -> """{"status":"refused","message":"Not possible","page":${page(4, speed = 1.5)}}"""
            }
        }
        following {
            val job = launch { controls.set(row("speechSpeed"), 1.5) }
            withTimeout(2_000) { while (controls.ui.value.wishes.isEmpty()) delay(5) }
            assertEquals(1.5, controls.ui.value.wishes["speechSpeed"])
            assertTrue(!controls.ui.value.canChange)
            job.join()
            assertTrue(same(1.5, row("speechSpeed").value))
            controls.set(row("listeningSounds"), false)
            assertTrue(controls.ui.value.wishes.isEmpty() && row("listeningSounds").value == true)
            assertEquals("Not possible", controls.ui.value.message)
            controls.set(row("listeningSounds"), true)   // it is that way already
        }
        assertEquals(2, changes.size)
        assertNull(changes[0].second.opt("owner"))
    }

    @Test fun `the Mac is told of a locked phone`() = runBlocking {
        var said: String? = null
        serve { c, _ -> if (c.requestURI.path == "/v1/settings") (if (c.requestHeaders.getFirst("If-None-Match") == null) page(1) else { Thread.sleep(300); null }) else { said = c.requestHeaders.getFirst("X-Phone-Locked"); """{"status":"refused","message":"Unlock your phone first.","page":${page(2)}}""" } }
        following {
            controls.set(row("listeningSounds"), false)
            assertNull(said)
            isLocked = true
            controls.set(row("listeningSounds"), false)
            assertEquals("1", said)
            assertEquals("Unlock your phone first.", controls.ui.value.message)
        }
    }

    @Test fun `what guards the Mac takes the owner, for a minute`() = runBlocking {
        serve { c, _ -> if (c.requestURI.path == "/v1/settings") (if (c.requestHeaders.getFirst("If-None-Match") == null) page(1) else { Thread.sleep(300); null }) else """{"status":"ok","message":null,"page":${page(2)}}""" }
        following {
            controls.set(row("listenForName"), true)
            assertTrue(changes.isEmpty() && controls.ui.value.waitsForOwner != null)
            controls.ownerChecked(false, "No match")
            assertTrue(changes.isEmpty() && controls.ui.value.run { waitsForOwner == null && wishes.isEmpty() && message == "No match" })
            controls.set(row("listenForName"), true)
            controls.ownerChecked(true, null)
            assertTrue(changes.single().second.getBoolean("owner"))
            controls.set(row("awakeMinutes"), 0)
            assertEquals(2, changes.size)
            clock = Controls.OWNER_MS
            controls.set(row("awakeMinutes"), 0)
            assertNotNull(controls.ui.value.waitsForOwner)
            controls.leave()
            clock = 0
            controls.set(row("awakeMinutes"), 0)   // left meanwhile, so it asks again
            assertNotNull(controls.ui.value.waitsForOwner)
        }
        assertEquals(2, changes.size)
    }

    @Test fun `a form stays open until the Mac has taken it, and a lost answer changes nothing twice`() = runBlocking {
        var tries = 0
        serve { c, body ->
            if (c.requestURI.path == "/v1/settings") return@serve if (c.requestHeaders.getFirst("If-None-Match") == null) page(1) else { Thread.sleep(300); null }
            when {
                body.getJSONObject("values").getInt("number") == 7 -> """{"status":"refused","message":"From 10 to 99","page":${page(2)}}"""
                !body.optBoolean("sure") -> """{"status":"ask","message":"Anyway?","page":${page(3)}}"""
                ++tries == 1 -> "not json"
                else -> """{"status":"ok","message":"Saved.","page":${page(4)}}"""
            }
        }
        following {
            val deed = controls.ui.value.settings!!.pages[0].sections[0].rows.last().deeds[0]
            controls.open(deed)
            controls.fill("number", 7)
            controls.save()
            assertEquals("From 10 to 99", controls.ui.value.draft?.problem)
            controls.fill("number", 31)
            assertNull(controls.ui.value.draft?.problem)
            controls.save()
            assertEquals("Anyway?", controls.ui.value.question?.first)
            controls.answer(true)
            assertTrue(controls.ui.value.run { draft == null && question == null && message == "Saved." && !isBusy })
        }
        val last = changes.takeLast(2)
        assertEquals(last[0].third, last[1].third)
        assertFalse(changes[0].third == last[0].third)
        assertEquals("w1", last[1].second.getString("was"))
    }

    @Test fun `an older Mac has no settings to show, and without a Mac nothing can be changed`() = runBlocking {
        server.createContext("/") { c -> c.requestBody.readAllBytes(); """{"error":"There is nothing here."}""".toByteArray().let { c.sendResponseHeaders(404, it.size.toLong()); c.responseBody.write(it) }; c.close() }
        server.start()
        controls.follow()
        assertTrue(controls.ui.value.run { isTooOld && !canChange && message == null })
        val row = MacSettings.parse(JSONObject(page(1))).pages[0].sections[0].rows[1]
        controls.set(row, false)
        assertTrue(controls.ui.value.wishes.isEmpty())
    }
}
