import Testing
@testable import Jarvis

@MainActor struct CaptionsTests {
    private func ui(_ reply: String?, question: String? = nil, confirm: Confirm? = nil, _ saying: Saying? = nil) -> Ui {
        var ui = Ui()
        ui.state = MacState(phase: reply == nil ? .thinking : .idle, reply: reply, question: question, confirm: confirm, speech: "a")
        ui.saying = saying
        return ui
    }

    private func marked(_ caption: Caption?) -> String? { caption.flatMap { caption in caption.now.map { String(caption.text[$0]) } } }

    @Test func showsTheReplyOrTheQuestionAlsoWithoutSound() {
        #expect(Ui().caption == nil && ui(nil).caption == nil)
        #expect(ui("It is late.").caption == Caption(text: "It is late."))
        #expect(ui("Old.", question: "Which one?").caption?.text == "Which one?")
    }

    @Test func marksWhatIsBeingSaidInAReplyThatGrowsAndSaysThingsTwice() throws {
        var saying = Saying(text: "Why?", speech: "a")
        saying.begin("Why?")
        #expect(marked(ui("Why? Because.", saying).caption) == "Why?")
        let long = "Why? Because.\nWhy? No idea."
        saying.begin("Because.")
        saying.begin("Why?")
        saying.begin("Why?")   // said again after a break
        let now = try #require(ui(long, saying).caption?.now)
        #expect(long.distance(from: long.startIndex, to: now.lowerBound) == 14 && long[now] == "Why?")
        // Words that aren't in the text: nothing is marked, and it goes on with the next.
        #expect(Caption.said(long, ["Why?", "Hm."]) == nil && Caption.said(long, []) == nil)
        #expect(Caption.said(long, ["Why?", "Hm.", "No idea."]).map { String(long[$0]) } == "No idea.")
    }

    @Test func showsAnAlertOnlyWhileItIsSaidAndNothingBesideAQuestionForAYes() {
        let alert = Saying(text: "Your chat is done.", speech: "alert", begun: ["Your chat is done."])
        #expect(marked(ui("It is late.", alert).caption) == "Your chat is done.")
        #expect(ui("It is late.").caption?.text == "It is late.")
        #expect(ui(nil, Saying(text: "One moment.", speech: "b")).caption?.text == "One moment.")
        #expect(ui("It is late.", confirm: Confirm(id: "c", what: "Send it"), alert).caption == nil)
    }

    @Test func longCaptionsStayLongerAndLongestWithoutSound() {
        let long = String(repeating: "word ", count: 40), endless = String(repeating: "word ", count: 500)
        #expect(Caption.lingers("Good morning.", heard: true) == .milliseconds(3_160))
        #expect((.milliseconds(3_500) ... .milliseconds(5_000)).contains(Caption.lingers("Good morning.", heard: false)))
        #expect((.milliseconds(6_000) ... .milliseconds(7_000)).contains(Caption.lingers(long, heard: true)))
        #expect((.milliseconds(15_000) ... .milliseconds(18_000)).contains(Caption.lingers(long, heard: false)))
        #expect(Caption.lingers(endless, heard: true) == .seconds(10) && Caption.lingers(endless, heard: false) == .seconds(60))
        #expect(Caption.lingers("今天早上地铁又晚点了，所以我们沿着河边走。", heard: false) > Caption.lingers("好的。", heard: false))
    }

    @Test func sizesGrow() {
        #expect(LiveSize.medium.pixels == 250 && LiveSize.allCases.map(\.pixels) == LiveSize.allCases.map(\.pixels).sorted())
    }
}
