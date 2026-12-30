import Testing
@testable import Aurafall

@Test func theSoundTellsWhichSentencesItHolds() {
    let text = "Black holes are very heavy. Even light can't get away! Why? Because they pull so hard that nothing is fast enough to leave them again."
    #expect(SentenceTimes.sentences(of: text) == ["Black holes are very heavy.", "Even light can't get away!", "Why?", "Because they pull so hard that nothing is fast enough to leave them again."])
    #expect(SentenceTimes.sentences(of: "Ask Dr. Smith at 3.5 p.m. today.\n2. Go") == ["Ask Dr. Smith at 3.5 p.m. today.", "2. Go"] && SentenceTimes.sentences(of: " … ").isEmpty)
    #expect(SentenceTimes.sentences(of: "黑洞很重。光也逃不掉！") == ["黑洞很重。", "光也逃不掉！"])
    // One by one, two together, and all at once, at any pace.
    for pace in [0.85, 1, 1.2] {
        var times = SentenceTimes(text)
        #expect(times.next(2 * pace).map(\.text) == ["Black holes are very heavy."])
        let two = times.next(2.6 * pace)
        #expect(two.map(\.text) == ["Even light can't get away!", "Why?"] && two[0].at == 0 && two[1].at > 1 && two[1].at < 2.8)
        #expect(times.next(4.9 * pace).count == 1 && times.next(1).isEmpty)
        var whole = SentenceTimes(text)
        #expect(whole.next(9.6 * pace).count == 4)
        // One word, then a pause, is a sentence of its own.
        var short = SentenceTimes("Why? Nobody knows. She waited under an old net until the evening.")
        #expect(short.next(0.8 * pace).map(\.text) == ["Why?"] && short.next(1.2 * pace).map(\.text) == ["Nobody knows."] && short.next(3 * pace).count == 1)
    }
}
