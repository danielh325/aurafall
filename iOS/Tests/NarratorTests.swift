@testable import Jarvis
import Testing

struct NarratorTests {
    private let old = MacState(seq: 5, heard: "scroll down", reply: "Done.", speech: "old")

    /// After the app was opened, with a reply from earlier still in the state.
    private func narrator(_ first: MacState? = nil) -> Narrator {
        var narrator = Narrator()
        #expect(narrator.next(first ?? old) == nil)
        return narrator
    }

    private func with(_ state: MacState, _ change: (inout MacState) -> Void) -> MacState {
        var new = state
        change(&new)
        return new
    }

    @Test func saysTheReplyOnceWithTheMacsRecording() {
        var narrator = narrator()
        narrator.sent()
        #expect(narrator.next(old) == nil)
        #expect(narrator.next(MacState(seq: 6, phase: .thinking, heard: "open chrome")) == nil)
        let reply = MacState(seq: 8, heard: "open chrome", reply: "Chrome is open.", speech: "s1")
        #expect(narrator.next(reply) == Line(text: "Chrome is open.", speech: "s1"))
        #expect(narrator.next(with(reply) { $0.seq = 9 }) == nil)
        #expect(!narrator.isWaiting)
    }

    @Test func withoutARecordingThePhoneSaysItEvenIfItIsTheSameAsBefore() {
        let silent = with(old) { $0.speech = nil }
        var narrator = narrator(silent)
        narrator.sent()
        #expect(narrator.next(MacState(seq: 6, phase: .acting, heard: "scroll down")) == nil)
        #expect(narrator.next(with(silent) { $0.seq = 7 }) == Line(text: "Done."))
        // So quick that nothing but the number changes. Only the Mac's answer shows that it's a new reply.
        narrator.sent()
        #expect(narrator.next(with(silent) { $0.seq = 8 }) == nil)
        #expect(narrator.accepted("scroll down") == nil)   // the old reply isn't the answer yet
        #expect(narrator.next(with(silent) { $0.seq = 9 }) == Line(text: "Done."))
    }

    @Test func ignoresAnOldReplyWhenSomethingElseChangedOrTheRequestFailed() {
        var narrator = narrator()
        narrator.sent()
        #expect(narrator.next(with(old) { $0.seq = 6 }) == nil)
        #expect(narrator.isWaiting)
        narrator.giveUp()
        #expect(narrator.next(with(old) { $0.seq = 7 }) == nil)
    }

    @Test func recognisesTheReplyToARequestSentBeforeTheFirstStateArrived() {
        var narrator = Narrator()
        narrator.sent()
        #expect(narrator.next(MacState(seq: 3, heard: "open chrome", reply: "Chrome is open.")) == nil)   // could still be from yesterday
        #expect(narrator.accepted("open chrome") == Line(text: "Chrome is open."))
    }

    @Test func alsoSaysWhatArrivesLaterSuchAsTheResultOfABackgroundAgent() {
        var narrator = narrator()
        #expect(narrator.next(with(old) { ($0.seq, $0.reply, $0.speech) = (6, "The tests pass now.", "s2") }) == Line(text: "The tests pass now.", speech: "s2"))
        #expect(narrator.next(with(old) { ($0.seq, $0.reply, $0.speech) = (7, "The other one failed.", nil) }) == Line(text: "The other one failed."))
        #expect(narrator.next(MacState(seq: 8, phase: .error, label: "Something went wrong")) == nil)   // of someone else's request
    }

    @Test func speaksUpWhenTheUserHasLeftTheMacAndItHandsOver() {
        var narrator = narrator(with(old) { $0.speech = nil })
        #expect(narrator.next(MacState(seq: 6, phase: .acting, label: "Opening Mail")) == nil)   // asked at the Mac, so far nothing for this phone
        #expect(narrator.next(MacState(seq: 7, phase: .confirming, confirm: Confirm(id: "c1", what: "Send it"))) == Line(text: "Send it? Say yes or no."))
        #expect(narrator.next(MacState(seq: 8, phase: .acting)) == nil)
        #expect(narrator.next(MacState(seq: 9, reply: "Done.")) == Line(text: "Done."))   // the same words as last time
    }

    @Test func aCountdownIsSilentButTheSameQuestionIsAskedIfItStopsCounting() {
        var narrator = narrator()
        narrator.sent()
        let asked = MacState(seq: 6, phase: .confirming, heard: "send it", confirm: Confirm(id: "c1", what: "Send it", secondsLeft: 5))
        #expect(narrator.next(asked) == nil)
        #expect(narrator.next(with(asked) { ($0.seq, $0.confirm?.secondsLeft) = (7, 4) }) == nil)
        #expect(narrator.next(with(asked) { ($0.seq, $0.confirm?.secondsLeft) = (8, nil) }) == Line(text: "Send it? Say yes or no."))
        #expect(narrator.next(MacState(seq: 9, heard: "send it", reply: "Sent.")) == Line(text: "Sent."))
    }

    @Test func saysARemarkOnceAndOnlyWhileTheReplyIsStillToCome() {
        var narrator = narrator()
        let busy = MacState(seq: 6, phase: .acting, heard: "open chrome", aside: Aside(id: "a1", text: "One moment.", speech: "s5"))
        #expect(narrator.meanwhile(busy) == nil)   // nobody here waits
        narrator.sent()
        #expect(narrator.next(busy) == nil)
        #expect(narrator.meanwhile(busy) == Line(text: "One moment.", speech: "s5"))
        #expect(narrator.meanwhile(busy) == nil)
        let done = MacState(seq: 7, heard: "open chrome", reply: "Chrome is open.", aside: Aside(id: "a2", text: "Nearly there."))
        #expect(narrator.next(done) == Line(text: "Chrome is open."))
        #expect(narrator.meanwhile(done) == nil)
    }

    @Test func asksForAYesOnceThenSaysTheResult() {
        var narrator = narrator()
        narrator.sent()
        // As the Mac does it: the question is also the reply, until it is answered.
        let confirming = MacState(seq: 6, phase: .confirming, reply: "Should I go ahead? Send this to Sam.", confirm: Confirm(id: "c1", what: "Send this to Sam."), speech: "q1")
        #expect(narrator.next(confirming) == Line(text: "Send this to Sam? Say yes or no.", speech: "q1"))
        #expect(narrator.next(with(confirming) { $0.seq = 7 }) == nil)
        #expect(narrator.next(MacState(seq: 8, phase: .acting)) == nil)
        #expect(narrator.next(MacState(seq: 9, phase: .confirming, confirm: Confirm(id: "c2", what: "Delete it")))?.text == "Delete it? Say yes or no.")
        #expect(narrator.next(MacState(seq: 10, reply: "Deleted.", speech: "s1")) == Line(text: "Deleted.", speech: "s1"))
    }

    @Test(arguments: ["q1", nil]) func doesNotRepeatTheQuestionWhenStopped(_ speech: String?) {
        var narrator = narrator()
        narrator.sent()
        let confirming = MacState(seq: 6, phase: .confirming, reply: "Should I go ahead? Send it", confirm: Confirm(id: "c1", what: "Send it"), speech: speech)
        #expect(narrator.next(confirming) != nil)
        #expect(narrator.next(with(confirming) { ($0.seq, $0.phase, $0.confirm) = (7, .idle, nil) }) == nil)
        #expect(!narrator.isWaiting)
        let asking = MacState(seq: 8, phase: .asking, reply: "Which Sam?", question: "Which Sam?", speech: speech.map { $0 + "b" })
        #expect(narrator.next(asking)?.text == "Which Sam?")
        narrator.sent()
        #expect(narrator.next(with(asking) { ($0.seq, $0.phase, $0.question) = (9, .thinking, nil) }) == nil)
        #expect(narrator.next(with(asking) { ($0.seq, $0.phase, $0.question) = (10, .idle, nil) }) == nil)
    }

    @Test(arguments: ["s1", nil]) func anEarlyReplyIsSaidAtOnceAndNotAgainAtTheEnd(_ speech: String?) {
        var narrator = narrator()
        narrator.sent()
        #expect(narrator.next(MacState(seq: 6, phase: .acting, reply: "Opening it.", speech: speech)) == Line(text: "Opening it.", speech: speech))
        #expect(narrator.next(MacState(seq: 7, reply: "Opening it.", speech: speech)) == nil)
        #expect(!narrator.isWaiting)
    }

    @Test func saysWhatWentWrong() {
        var narrator = narrator()
        narrator.sent()
        #expect(narrator.next(MacState(seq: 6, phase: .error, label: "Claude isn't signed in.")) == Line(text: "Claude isn't signed in."))
    }
}
