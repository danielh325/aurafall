package local.aurafall.phone

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProtocolTest {
    @Test fun `reads the state from the protocol document`() {
        val state = MacState.parse("""{"seq": 12, "phase": "confirming", "label": "Opening Chrome", "heard": "open chrome",
            "reply": "Chrome is open.", "question": null, "confirm": {"id": "a-1", "what": "Send this to Sam"}, "speech": null, "away": false}""")
        assertEquals(MacState(12, "confirming", "Opening Chrome", "open chrome", "Chrome is open.", confirm = Confirm("a-1", "Send this to Sam")), state)
        assertTrue(state.isWorking)
    }

    @Test fun `the first state after connecting is never a hand-over to the Mac`() {
        fun state(macListens: Long?) = MacState(1, "idle", macListens = macListens)
        assertFalse(state(5).hasMovedSince(null))
        assertFalse(state(5).hasMovedSince(state(5)))
        assertFalse(state(null).hasMovedSince(state(5)))
        assertTrue(state(6).hasMovedSince(state(5)))
        assertTrue(state(1).hasMovedSince(state(null)))
    }

    @Test fun `accepts a state with fields missing and drops ids that could change a request`() {
        val state = MacState.parse("""{"seq":1,"phase":"idle","speech":"../v1/screen","confirm":{"id":"a/b","what":"x"},"new":1}""")
        assertNull(state.speech)
        assertNull(state.confirm)
        assertNull(state.reply)
        assertFalse(state.isWorking)
    }

    @Test fun `agent alerts are separate from replies and wait while either device is busy`() {
        val id = "020da63d-81bb-4dd4-8f67-b8df913e6b86"
        val state = MacState.parse("""{"seq":3,"phase":"idle","reply":"An ordinary reply","agentAlertsReady":true,"agentAlerts":[
            {"id":"$id","text":"Codex finished running tests.","lang":"en"},
            {"id":"../speech/other","text":"Different request","lang":"zh"}]}""")
        assertEquals(listOf(AgentAlert(id, "Codex finished running tests.", Lang.EN)), state.agentAlerts)
        assertEquals("An ordinary reply", state.reply)
        val phone = Ui(isConnected = true, state = state)
        assertTrue(phone.isReadyForAgentAlert)
        assertFalse(phone.copy(isListening = true).isReadyForAgentAlert)
        assertFalse(phone.copy(isSending = true).isReadyForAgentAlert)
        assertFalse(phone.copy(isWaiting = true).isReadyForAgentAlert)
        assertFalse(phone.copy(isSpeaking = true).isReadyForAgentAlert)
        assertFalse(phone.copy(isConnected = false).isReadyForAgentAlert)
        assertFalse(phone.copy(state = state.copy(phase = "acting")).isReadyForAgentAlert)
        assertFalse(phone.copy(state = state.copy(agentAlertsReady = false)).isReadyForAgentAlert)
        assertTrue(MacState.parse("""{"seq":4,"phase":"idle"}""").agentAlerts.isEmpty())
    }

    @Test fun `the one button stops what is going on, and otherwise talks`() {
        val idle = Ui(isConnected = true, state = MacState.parse("""{"seq":1,"phase":"idle"}"""))
        assertFalse(idle.tapStops)
        for (busy in listOf(idle.copy(isSending = true), idle.copy(isWaiting = true), idle.copy(isSpeaking = true), idle.copy(state = idle.state!!.copy(phase = "acting")))) assertTrue(busy.tapStops)
        assertFalse(idle.copy(isListening = true).tapStops)   // that sends
        // A question is answered by talking.
        assertFalse(idle.copy(isWaiting = true, state = idle.state!!.copy(question = "Which Sam?")).tapStops)
        assertFalse(idle.copy(isWaiting = true, state = idle.state!!.copy(confirm = Confirm("c", "Send it?"))).tapStops)
    }

    @Test fun `only a question for this phone is shown as one`() {
        fun shown(state: MacState) = Ui(macName = "Mac", isConnected = true, state = state).run { status(Texts.english) to publicStatus(Texts.english) }
        assertEquals("Has a question for you" to "Has a question for you", shown(MacState(1, "asking", "Waiting for you", question = "Which Sam?")))
        assertEquals("Needs your yes or no" to "Needs your yes or no", shown(MacState(2, "confirming", "Waiting for you", confirm = Confirm("a", "Send it"))))
        assertEquals("Pending" to "Pending", shown(MacState(3, "asking", "Waiting for an answer at the Mac")))
        assertEquals("" to "", shown(MacState(4, "idle", "Your Mac is locked")))
    }

    @Test fun `finds the pairing link`() {
        val link = PairingLink("my-mac.tail1234.ts.net", "Ab3dE6gH9k")
        assertEquals(link, PairingLink.find("https://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k", debug = false))
        assertEquals(link, PairingLink.find("Here: https://My-Mac.tail1234.ts.net#pair=Ab3dE6gH9k thanks", debug = false))
        assertEquals(link, PairingLink.find("aurafall://pair?host=my-mac.tail1234.ts.net&code=Ab3dE6gH9k", debug = false))
    }

    @Test fun `refuses links to anything but a Mac on the tailnet`() {
        listOf(
            "http://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k",          // not encrypted
            "https://ts.net.example.com/#pair=Ab3dE6gH9k",
            "https://evil.com/my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k",
            "https://a.ts.net@evil.com/#pair=Ab3dE6gH9k",
            "https://a.ts.net:8443/#pair=Ab3dE6gH9k",
            "https://notts.net/#pair=Ab3dE6gH9k",
            "https://my-mac.tail1234.ts.net/#pair=short",
            "https://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9kX",        // 11 characters
            "aurafall://pair?host=evil.com&code=Ab3dE6gH9k",
            "aurafall://pair?host=evil.com%2F.ts.net&code=Ab3dE6gH9k",
            "http://10.0.2.2:47615/#pair=Ab3dE6gH9k",                  // only in debug builds
            "",
        ).forEach { assertNull(it, PairingLink.find(it, debug = false)) }
        assertEquals("http://10.0.2.2:47615", PairingLink.address(PairingLink.find("http://10.0.2.2:47615/#pair=Ab3dE6gH9k", debug = true)!!.host))
        assertNull(PairingLink.find("http://192.168.1.2:80/#pair=Ab3dE6gH9k", debug = true))
    }

    @Test fun `only the user starts a recording, not a car that connects or earbuds that are taken out`() {
        fun wantsToTalk(key: Int, isSpeaking: Boolean = false, sinceConnected: Long = 60_000) = HeadsetButton.wantsToTalk(key, isSpeaking, sinceConnected)
        listOf(KeyEvent.KEYCODE_HEADSETHOOK, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE).forEach { assertTrue(wantsToTalk(it, isSpeaking = true, sinceConnected = 1_000)) }
        assertTrue(wantsToTalk(KeyEvent.KEYCODE_MEDIA_PLAY))
        assertFalse(wantsToTalk(KeyEvent.KEYCODE_MEDIA_PLAY, sinceConnected = 3_000))
        assertTrue(wantsToTalk(KeyEvent.KEYCODE_MEDIA_PAUSE))   // some send it for every other press
        assertFalse(wantsToTalk(KeyEvent.KEYCODE_MEDIA_PAUSE, isSpeaking = true))
    }

    @Test fun `only clear words count as yes or no`() {
        listOf("Yes.", "Yes, please!", "Go ahead.", "Yes, do it", "Send it, please").forEach { assertEquals(it, true, yesOrNo(it)) }
        listOf("No.", "nope", "No, thanks.", "Don’t.", "Stop!", "No, don't do it", "Cancel that").forEach { assertEquals(it, false, yesOrNo(it)) }
        listOf("yes but change the title", "yes no", "okay", "mm", "not sure", "no yes", "yesterday", "I don't know", "send it to Alex", "please", "", null, "...")
            .forEach { assertNull(it, yesOrNo(it)) }
    }

    @Test fun `quiet hours go over midnight, and nonsense is none`() {
        fun quiet(json: String) = MacState.parse("""{"seq": 1, "phase": "idle"$json}""").quiet
        assertTrue(MacState.parse("""{"seq":1,"phase":"idle","unasked":true}""").isUnasked && !MacState.parse("""{"seq":1,"phase":"idle"}""").isUnasked)
        assertEquals(Quiet(1380, 540), quiet(""", "quiet": {"from": 1380, "to": 540}"""))
        for (json in listOf("", """, "quiet": null""", """, "quiet": {"from": 1380}""", """, "quiet": {"from": -5, "to": 1440}""")) assertNull(quiet(json))
        val night = Quiet(1380, 540)
        assertTrue(night.contains(1380) && night.contains(0) && night.contains(539) && !night.contains(540) && !night.contains(1379))
        assertTrue(Quiet(60, 120).contains(60) && !Quiet(60, 120).contains(120) && !Quiet(600, 600).contains(600))
    }

    @Test fun `a countdown and what is said meanwhile`() {
        val state = MacState.parse("""{"seq": 1, "phase": "confirming", "confirm": {"id": "c1", "what": "Send it", "secondsLeft": 7}, "aside": {"id": "a1", "text": "Just one moment.", "lang": "en", "speech": null}}""")
        assertEquals(Confirm("c1", "Send it", 7), state.confirm)
        assertEquals(Aside("a1", "Just one moment.", null, Lang.EN), state.aside)
        val plain = MacState.parse("""{"seq": 1, "phase": "confirming", "confirm": {"id": "c1", "what": "Send it"}, "aside": {"text": "No number"}}""")
        assertNull(plain.confirm?.secondsLeft)
        assertNull(plain.aside)
    }
}
