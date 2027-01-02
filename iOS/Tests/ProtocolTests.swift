import Foundation
@testable import Jarvis
import Testing

struct ProtocolTests {
    private func parse(_ json: String) throws -> MacState { try JSONDecoder().decode(MacState.self, from: Data(json.utf8)) }

    @Test func readsTheStateFromTheProtocolDocument() throws {
        let state = try parse("""
            {"seq": 12, "phase": "confirming", "label": "Opening Chrome", "heard": "open chrome",
             "reply": "Chrome is open.", "question": null, "confirm": {"id": "a-1", "what": "Send this to Sam"}, "speech": null, "away": false}
            """)
        #expect(state == MacState(seq: 12, phase: .confirming, label: "Opening Chrome", heard: "open chrome", reply: "Chrome is open.", confirm: Confirm(id: "a-1", what: "Send this to Sam")))
        #expect(state.isWorking)
    }

    @Test func acceptsAStateWithFieldsMissingAndDropsIDsThatCouldChangeARequest() throws {
        #expect(try parse(#"{"seq":1,"phase":"idle","speech":"../v1/screen","confirm":{"id":"a/b","what":"x"},"new":1}"#) == MacState(seq: 1))
    }

    @Test func onlyAQuestionForThisPhoneIsShownAsOne() {
        func shown(_ state: MacState) -> [String] {
            let ui = Ui(macName: "Mac", isConnected: true, state: state)
            return [ui.status, ui.publicStatus]
        }
        #expect(shown(MacState(phase: .asking, label: "Waiting for you", question: "Which Sam?")) == ["Has a question for you", "Has a question for you"])
        #expect(shown(MacState(phase: .confirming, label: "Waiting for you", confirm: Confirm(id: "a", what: "Send it"))) == ["Needs your yes or no", "Needs your yes or no"])
        #expect(shown(MacState(phase: .asking, label: "Waiting for an answer at the Mac")) == ["Waiting for an answer at the Mac", "Working"])
        #expect(shown(MacState(label: "Your Mac is locked")) == ["Your Mac is locked", "Ready"])
    }

    @Test func aLockedMacAnErrorOrNoConnectionIsNotReady() {
        func isReady(_ state: MacState, isConnected: Bool = true) -> Bool { Ui(macName: "Mac", isConnected: isConnected, state: state).isReady }
        #expect(isReady(MacState(label: "Ready")) && isReady(MacState(label: "就绪")) && isReady(MacState()))
        #expect(!isReady(MacState(label: "Your Mac is locked")))
        #expect(!isReady(MacState(phase: .error, label: "Claude isn’t signed in")))
        #expect(!isReady(MacState(label: "Ready"), isConnected: false))
    }

    @Test func readsCountdownsRemarksAndQuietHours() throws {
        let state = try parse("""
            {"seq": 1, "phase": "confirming", "confirm": {"id": "a", "what": "Send it", "secondsLeft": 4}, "unasked": true,
             "aside": {"id": "b", "text": "马上就好。", "lang": "zh", "speech": "s"}, "quiet": {"from": 1380, "to": 540}}
            """)
        #expect(state.confirm == Confirm(id: "a", what: "Send it", secondsLeft: 4))
        #expect(state.aside == Aside(id: "b", text: "马上就好。", speech: "s", lang: .zh))
        #expect(state.quiet == Quiet(from: 1380, to: 540) && state.isUnasked)
        let odd = try parse(#"{"seq": 1, "phase": "confirming", "confirm": {"id": "a", "what": "x", "secondsLeft": -1}, "aside": {"id": "b"}, "quiet": {"from": 0, "to": 1440}}"#)
        #expect(odd.confirm?.secondsLeft == nil && odd.aside == nil && odd.quiet == nil && !odd.isUnasked)
    }

    @Test func quietHoursCanGoOverMidnight() {
        let night = Quiet(from: 1380, to: 540), noon = Quiet(from: 720, to: 780)
        #expect([1379, 1380, 0, 539, 540].map(night.contains) == [false, true, true, true, false])
        #expect([719, 720, 779, 780].map(noon.contains) == [false, true, true, false])
        #expect(!Quiet(from: 60, to: 60).contains(60))
    }

    @Test func handsFreeStaysOnTheIslandAcrossTurns() throws {
        var ui = Ui(isConnected: true, handsFree: true)
        #expect(ui.activity?.step == .standby)
        #expect(ui.activity?.canEndHandsFree == true)
        ui.inConversation = true
        #expect(ui.activity?.step == .conversation)
        ui.isSending = true
        #expect(ui.activity?.step == .working)
        ui.isSending = false
        ui.isSpeaking = true
        #expect(ui.activity?.step == .speaking)
        ui.isSpeaking = false
        ui.state = MacState(phase: .asking, label: "Secret", question: "Private")
        #expect(ui.activity?.step == .asking)
        #expect(ui.activity?.status == "Has a question for you")
        ui.state = nil
        ui.inConversation = false
        #expect(ui.activity?.step == .standby)
        ui.handsFree = false
        #expect(ui.activity == nil)
    }

    @Test func theLockScreenShowsNothingOfWhatWasSaid() {
        var ui = Ui(macName: "Mac", isConnected: true, state: MacState(phase: .acting, label: "Opening Mail", heard: "write to Sam"))
        #expect(ui.activity == nil)   // nobody waits for it here
        ui.isWaiting = true
        #expect(ui.activity == .init(step: .working, status: "Pending"))
        ui.state?.confirm = Confirm(id: "a", what: "Send it to Sam")
        #expect(ui.activity == .init(step: .approval, status: "Open Jarvis to review"))
        ui.state?.confirm?.secondsLeft = 5
        #expect(ui.activity == .init(step: .working, status: "Pending"))
        ui.isListening = true
        #expect(ui.activity == .init(step: .listening, status: "Listening"))
    }

    @Test(arguments: [
        "https://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k",
        "Here: https://My-Mac.tail1234.ts.net#pair=Ab3dE6gH9k thanks",
        "aurafall://pair?host=my-mac.tail1234.ts.net&code=Ab3dE6gH9k",
        "jarvis://pair?host=my-mac.tail1234.ts.net&code=Ab3dE6gH9k",
    ]) func findsThePairingLink(_ text: String) {
        let link = PairingLink(in: text, debug: false)
        #expect(link?.host == "my-mac.tail1234.ts.net")
        #expect(link?.code == "Ab3dE6gH9k")
    }

    @Test(arguments: [
        "http://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k",          // not encrypted
        "https://ts.net.example.com/#pair=Ab3dE6gH9k",
        "https://evil.com/my-mac.tail1234.ts.net/#pair=Ab3dE6gH9k",
        "https://a.ts.net@evil.com/#pair=Ab3dE6gH9k",
        "https://a.ts.net:8443/#pair=Ab3dE6gH9k",
        "https://notts.net/#pair=Ab3dE6gH9k",
        "https://my-mac.tail1234.ts.net/#pair=short",
        "https://my-mac.tail1234.ts.net/#pair=Ab3dE6gH9kX",        // 11 characters
        "jarvis://pair?host=evil.com&code=Ab3dE6gH9k",
        "jarvis://pair?host=evil.com%2F.ts.net&code=Ab3dE6gH9k",
        "http://127.0.0.1:47615/#pair=Ab3dE6gH9k",                 // only in debug builds
        "",
    ]) func refusesLinksToAnythingButAMacOnTheTailnet(_ text: String) { #expect(PairingLink(in: text, debug: false) == nil) }

    @Test func directLinksRequireATicketAndOneTimeCode() {
        let ticket = "endpoint" + String(repeating: "a", count: 70)
        let link = PairingLink(in: "jarvis://pair?link=\(ticket)&code=Ab3dE6gH9k")
        #expect(link?.ticket == ticket && link?.code == "Ab3dE6gH9k")
        #expect(PairingLink(in: "aurafall://pair?link=invalid&code=Ab3dE6gH9k") == nil)
        #expect(PairingLink(in: "jarvis://pair?link=\(ticket)") == nil)
    }

    @Test func understandsAutomaticLanguageAndAlerts() throws {
        let state = try parse(#"{"seq":1,"phase":"idle","auto":true,"agentAlertsReady":true,"agentAlerts":[{"id":"96696344-0225-475C-9DB1-3BE91A0D729A","text":"Done","lang":"en"}]}"#)
        #expect(state.auto && state.agentAlertsReady && state.agentAlerts.first?.text == "Done")
    }

    @Test func aTestServerIsOnlyOnThisComputer() throws {
        let link = try #require(PairingLink(in: "http://127.0.0.1:47615/#pair=Ab3dE6gH9k", debug: true))
        #expect(PairingLink.address(of: link.host) == "http://127.0.0.1:47615")
        #expect(PairingLink(in: "http://192.168.1.2:80/#pair=Ab3dE6gH9k", debug: true) == nil)
    }

    @Test func onlyClearWordsCountAsYesOrNo() {
        for yes in ["Yes.", "Yes, please!", "Go ahead.", "Yes, do it", "Send it, please"] { #expect(yesOrNo(yes) == true, "\(yes)") }
        for no in ["No.", "nope", "No, thanks.", "Don’t.", "Stop!", "No, don't do it", "Cancel that"] { #expect(yesOrNo(no) == false, "\(no)") }
        for other in ["yes but change the title", "yes no", "okay", "mm", "not sure", "no yes", "yesterday", "I don't know", "send it to Alex", "please", "", "..."] { #expect(yesOrNo(other) == nil, "\(other)") }
        #expect(yesOrNo(nil) == nil)
    }
}

struct ConsentMigrationTests {
    @Test func oldPairingRequiresPermission() throws {
        let legacy = Data(#"{"host":"test.example.ts.net","name":"Test","token":"test"}"#.utf8)
        var paired = try JSONDecoder().decode(Paired.self, from: legacy)
        #expect(paired.aiConsentV2 == nil)
        paired.aiConsentV2 = true
        let saved = try JSONEncoder().encode(paired)
        #expect(try JSONDecoder().decode(Paired.self, from: saved).aiConsentV2 == true)
    }

    @Test func theReturnKeySendsFromAnywhereButPastedTextWaits() {
        #expect(sentByReturn("Open Chrome", "Open Chrome\n") == "Open Chrome")
        #expect(sentByReturn("Open Chrome", "Open\n Chrome") == "Open Chrome")
        #expect(sentByReturn("open teh", "open the\n") == "open the")   // corrected in the same moment
        #expect(sentByReturn("", "\n") == "")
        for (old, new) in [("", "Open Chrome\n"), ("Fix this: ", "Fix this: no such file\n"), ("", "one\ntwo"), ("one\ntwo", "ones\ntwo"), ("one\ntwo", "onetwo"), ("Open", "Open C")] {
            #expect(sentByReturn(old, new) == nil, "\(old) → \(new)")
        }
    }
}
