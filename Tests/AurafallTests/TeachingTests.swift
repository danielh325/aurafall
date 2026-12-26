import Foundation
import Testing
@testable import Aurafall

@Test func situationsAreWellFormed() {
    #expect(Situation.all.count == 30 && Situation.all.map(\.id) == Array(1...30))
    for situation in Situation.all {
        #expect(situation.choices.count == 3 && Set(situation.choices).count == 3, "\(situation.id)")
        #expect(situation.choices.contains("") == Situation.quick.contains(situation.id), "\(situation.id)")
    }
    // Taking the first answer every time must not teach "short" or "long".
    let firstIsShortest = Situation.all.filter { s in s.choices.allSatisfy { $0.count >= s.choices[0].count } }.count
    #expect((5...15).contains(firstIsShortest))
}

@Test func commentsAboutRepliesAreNotTasks() {
    for text in ["Too long.", "That was too long", "way too much detail", "Next time just say done", "from now on, don't tell me the file names", "Be shorter next time", "In the future only mention what failed", "Tell me how long it took next time"] {
        #expect(Teaching.isCorrection(text), "\(text)")
    }
    for text in ["Next time I'm in Paris book the same hotel", "The line is too long, wrap it", "Tell me more", "Tell me the time", "Say hello to Ana", "Too long; didn't read, summarize the page", "From now on open links in Chrome", "Don't mention it to Sam", ""] {
        #expect(!Teaching.isCorrection(text), "\(text)")
    }
}

@MainActor private func lessons(_ pick: (Situation) -> String) -> [Teaching.Lesson] {
    Situation.all.map { .init(id: $0.id, request: $0.request, facts: $0.facts, wanted: pick($0)) }
}
private func shortest(_ s: Situation) -> String { s.choices.min { $0.count < $1.count }! }
private func longest(_ s: Situation) -> String { s.choices.max { $0.count < $1.count }! }

/// They all use the one shared store, so they take turns.
extension SharedAgentTests {
    @MainActor @Test func answersBecomeInstructions() async {
        let teaching = Teaching.shared, settings = AppSettings.shared
        defer { teaching.forgetAll() }
        teaching.forgetAll()
        #expect(teaching.instructions == nil && teaching.next?.id == 1)
        for situation in Situation.all.prefix(20) { teaching.answer(situation, shortest(situation)) }
        teaching.answer(Situation.all[3], "  Fixed, and here is why.  ")
        #expect(teaching.lessons.count == 20 && teaching.next?.id == 21 && teaching.lessons[3].wanted == "Fixed, and here is why.")

        let held = Teaching.heldBack(teaching.lessons)
        #expect(held.count == 4)
        await teaching.learn { prompt in
            if prompt.contains("write a guide") { return "**Keep it to one short sentence.**" }
            // Without a guide it takes the longest; with one, what the user would pick.
            return held.map { lesson in
                let choices = Situation.with(lesson.id)!.choices
                return "\((prompt.contains("Their taste") ? choices.firstIndex(of: lesson.wanted) ?? 0 : choices.indices.max { choices[$0].count < choices[$1].count }!) + 1)"
            }.joined(separator: ", ")
        }
        #expect(settings.reportGuide == "Keep it to one short sentence." && teaching.problem == nil)
        #expect(teaching.fit == .init(before: 0, after: 3, of: 4))   // the one in the user's own words can't be picked
        #expect(settings.briefReplies == Teaching.Brief.silent.rawValue)
        #expect(teaching.instructions?.contains("one short sentence") == true && teaching.instructions?.contains("Fixed, and here is why.") == true)
        #expect((teaching.instructions?.count ?? 0) < 2500)
    }

    @MainActor @Test func aFailedLessonChangesNothing() async {
        let teaching = Teaching.shared
        defer { teaching.forgetAll() }
        teaching.forgetAll()
        await teaching.learn { _ in Issue.record("too few answers"); return "" }
        for situation in Situation.all.prefix(12) { teaching.answer(situation, longest(situation)) }
        AppSettings.shared.reportGuide = "What it knew before."
        await teaching.learn { _ in throw ToolError.failed("no connection") }
        #expect(AppSettings.shared.reportGuide == "What it knew before." && teaching.problem?.contains("no connection") == true && !teaching.isLearning)
    }

    @MainActor @Test func aCommentIsKeptAndNotSentAsATask() async throws {
        let session = Session.shared, teaching = Teaching.shared, settings = AppSettings.shared
        let before = (session.reply, session.transcript, session.phase, settings.speakReplies)
        settings.speakReplies = false
        defer { teaching.forgetAll(); (session.reply, session.transcript, session.phase, settings.speakReplies) = before }
        teaching.forgetAll()
        (session.phase, session.reply, session.transcript) = (.idle, "I opened the terminal, ran all the tests and they passed.", ["You: run the tests", "Aurafall: …"])
        session.submit("That was too long")
        #expect(session.phase == .idle && session.reply == "Got it.")
        #expect(teaching.corrections == [.init(request: "run the tests", reply: "I opened the terminal, ran all the tests and they passed.", comment: "That was too long")])
        #expect(teaching.instructions?.contains("too long") == true)
        (session.reply, session.transcript) = (nil, [])
        #expect(!session.isInstant("That was too long"))   // nothing was said that it could be about
    }

    /// Does learning work with the real Claude? Three pretend users answer all 30. Opt-in: AURAFALL_E2E=1 swift test --filter e2eTeaching
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eTeaching() async throws {
        let teaching = Teaching.shared
        defer { teaching.forgetAll() }
        let fresh: [(request: String, facts: String)] = [
            ("Run the tests", "148 passed, 2 failed: checkout total and coupon code. Both round the price wrong."),
            ("What's on my screen?", "Figma with the home page design. A Zoom call with 3 people. A notification that the disk is almost full."),
            ("Merge the pull request", "Merged. The branch was deleted. The deployment takes about 3 minutes."),
            ("Order printer paper", "Ordered 5 packs for 24 dollars. Arrives Tuesday."),
        ]
        let users: [(name: String, pick: (Situation) -> String)] = [
            ("few words", shortest), ("every detail", longest),
            ("offers a next step", { s in s.choices.first { $0.hasSuffix("?") } ?? s.choices.sorted { $0.count < $1.count }[1] }),
        ]
        var before = 0, after = 0
        for user in users {
            teaching.forgetAll()
            for situation in Situation.all { teaching.answer(situation, user.pick(situation)) }
            let began = Date()
            await teaching.learn()
            #expect(teaching.problem == nil)
            print("TEACH\t\(user.name)\tfit \(String(describing: teaching.fit))\t\(String(format: "%.0f s", Date().timeIntervalSince(began)))\n\t\(AppSettings.shared.reportGuide)")
            let tasks = fresh.enumerated().map { "\($0 + 1). Asked: \($1.request). What happened: \($1.facts)" }.joined(separator: "\n")
            let reports = try await Teaching.askClaude("You are a voice assistant on the user's Mac. Reply in plain text that is read aloud, in one short sentence, or two if the task had several parts.\n\n\(teaching.instructions ?? "")\n\nWrite your report to the user for each, one per line, numbered:\n\(tasks)")
            print("\t" + reports.replacingOccurrences(of: "\n", with: "\n\t"))
            (before, after) = (before + (teaching.fit?.before ?? 0), after + (teaching.fit?.after ?? 0))
        }
        #expect(after > before, "Claude picked \(after) as the users did, and \(before) without having learned")   // six guesses are too few to judge one user by
    }
}
