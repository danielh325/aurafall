import Foundation
import os

/// "Okay, let me see." for requests that take long, so that whoever asked knows it is working. Nothing of this goes through Claude.
/// Said where the request was, at the Mac or on the phone. A phone needs an app that can tell it from the reply, see `PhoneLink.fillIn`.
@MainActor
final class Meanwhile {
    static let shared = Meanwhile()

    /// Seconds after the request: if it is clearly a long one, if not, and until it says once more that it is still at it. (Tests wait less.)
    static var soon = 1.0, later = 3.0, muchLater = 30.0
    private static let tick = 0.1

    /// They take turns. None may sound like something the user would say to it, such as "hold on", in case the microphone hears it.
    static let first = ["Okay, let me see.", "Just one moment.", "Sure, give me a second.", "Alright, let me take a look.", "Got it, working on it.", "Okay, I'm on it."]
    static let firstChinese = ["好的，我看看。", "稍等一下。", "好，马上来。", "没问题，我来处理。"]
    static let still = ["Still working on it.", "This one takes a little longer.", "I'm still on it."]
    static let stillChinese = ["我还在处理。", "这个需要多一点时间。"]
    private var last: Set<String> = []
    /// Any of them but the one said last.
    func next(of phrases: [String]) -> String {
        let phrase = phrases.filter { !last.contains($0) }.randomElement() ?? phrases[0]
        last.subtract(phrases)
        last.insert(phrase)
        return phrase
    }

    /// How it is known that a request was meant for it. The microphone stays open until "bye", so what the user says to somebody else gets here as well.
    enum Meant: String {
        case typed = "it was typed", called = "its name or the button came just before", known = "the steps are known already"
    }
    /// Why anything was said, never what the request was.
    static let log = Logger(subsystem: "local.jarvis.app", category: "meanwhile")

    private var watch: Task<Void, Never>?
    var say: (String, Language) -> Bool = { Speaker.shared.fillIn($0, in: $1) }   // tests listen in

    /// Starts the clock for a request that was just made. Whatever comes first, the reply or a newer request, ends it.
    /// Unless it is certain that somebody `meant` it, nothing is said before Claude has begun to do something: it may only have overheard them.
    func begin(_ text: String, mayBeLong: Bool = true, meant: Meant? = .typed) {
        watch?.cancel()
        guard !Self.asksForSilence(text), !Voice.endsInGoodbye(text), !Agent.shared.isKeepingSilent else { return }
        let language = Language.of(text), asked = Session.shared.lastRequest, began = ContinuousClock.now
        let first = mayBeLong && Self.isLong(text) ? Self.soon : Self.later
        watch = Task {
            for (seconds, phrases) in [(first, language.isChinese ? Self.firstChinese : Self.first), (Self.muchLater, language.isChinese ? Self.stillChinese : Self.still)] {
                let words = next(of: phrases)
                try? await Task.sleep(until: began + .seconds(seconds))
                while !Task.isCancelled, isOpen(asked) {
                    if isGoodMoment, let why = meant?.rawValue ?? (Agent.shared.hasActed ? "Claude has begun to do something" : nil), say(words, language) {
                        Self.log.notice("said after \(Int(seconds)) s: \(why, privacy: .public)")
                        break
                    }
                    try? await Task.sleep(for: .seconds(Self.tick))
                }
                guard !Task.isCancelled, isOpen(asked) else { return }
            }
        }
    }

    /// Still the same request, and the user has been told nothing about it. A question or a takeover ends it too: by then they know.
    private func isOpen(_ asked: Date) -> Bool {
        let session = Session.shared
        switch session.phase { case .thinking, .acting: break; default: return false }
        return session.lastRequest == asked && !Agent.shared.hasReplied && (PhoneLink.shared.origin == nil || PhoneLink.shared.mayFillIn)
            && AppSettings.shared.briefReplies != Teaching.Brief.silent.rawValue
    }

    /// Not while the user talks, nor when the reply is just being written.
    private var isGoodMoment: Bool {
        let session = Session.shared
        return session.phase != Agent.reconnecting && !session.startedEarly && !Agent.shared.isWritingReply && !(session.micOn && Voice.shared.hasVoiceInProgress)
    }

    /// Whether the words alone show that this takes a while. Only clear cases: a wrong guess makes a quick reply wait for the end of the phrase.
    static func isLong(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"\b(research|investigate|compare|look into|step by step|in detail|one by one)\b|\bwrite\b.{0,30}\b(essay|report|article|story|speech)\b"#) || has("研究一下|调查|对比|比较一下|详细|逐个|一步一步|写.{0,8}(文章|报告|作文|故事|演讲)") { return true }
        let steps = text.components(separatedBy: .newlines).joined(separator: " ").lowercased()
        let joints = steps.matches(of: #/\b(?:and then|then|after that|afterwards|finally)\b|然后|接着|之后|最后/#).count
        return joints >= 2 || text.split(whereSeparator: \.isWhitespace).count >= 30 || text.unicodeScalars.count(where: \.properties.isIdeographic) >= 45
    }

    /// "Don't answer, I'm talking to somebody else."
    static func asksForSilence(_ text: String) -> Bool {
        text.range(of: #"\b(?:don['’]?t|do not|no need to|stop)\s+(?:\w+\s+)?(?:respond|responding|reply|replying|answer|answering|talk|talking|speak|speaking|say)\b|\b(?:be|stay|keep) (?:quiet|silent)\b|\b(?:not talking|wasn['’]?t talking|talking) to (?:you|some(?:one|body) else)\b|(?:别|不要|不用|不必)(?:回答|回复|说话|出声|吭声)|安静|不是(?:在)?跟你说"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
