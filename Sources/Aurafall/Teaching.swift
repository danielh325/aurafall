import Foundation

/// Learns how the user wants to be told things. Claude itself can't be retrained with a Claude login, so what is learned
/// from the user's choices goes into its instructions: a short guide, a few examples and their latest corrections.
@MainActor
final class Teaching: ObservableObject {
    static let shared = Teaching()

    /// One thing that was asked, what came of it, and what the user would have wanted to hear.
    struct Lesson: Codable, Equatable { let id: Int; let request, facts, wanted: String }
    /// "Too long", said about a real reply.
    struct Correction: Codable, Equatable { let request, reply, comment: String }
    /// How often Claude picks what the user picked, in situations it wasn't shown: without the guide and with it.
    struct Fit: Codable, Equatable { let before, after, of: Int }
    /// What to say after something quick and obvious, such as opening an app.
    enum Brief: String { case full, done, silent }

    @Published private(set) var lessons: [Lesson] { didSet { Self.save(lessons, "lessons") } }
    @Published private(set) var corrections: [Correction] { didSet { Self.save(corrections, "corrections") } }
    @Published private(set) var fit: Fit? { didSet { Self.save(fit, "lessonFit") } }
    @Published private(set) var isLearning = false
    @Published private(set) var problem: String?

    static let enoughLessons = 10, keptCorrections = 10, examplesShown = 6, guideLimit = 1500, wantedLimit = 400

    private init() {
        lessons = Self.load("lessons") ?? []
        corrections = Self.load("corrections") ?? []
        fit = Self.load("lessonFit")
    }

    // MARK: Practice

    var next: Situation? { Situation.all.first { situation in !lessons.contains { $0.id == situation.id } } }

    func answer(_ situation: Situation, _ wanted: String) {
        let lesson = Lesson(id: situation.id, request: situation.request, facts: situation.facts, wanted: String(wanted.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.wantedLimit)))
        lessons = (lessons.filter { $0.id != situation.id } + [lesson]).sorted { $0.id < $1.id }
    }
    func undo() { lessons = Array(lessons.dropLast()) }

    func forgetAll() {
        (lessons, corrections, fit, problem) = ([], [], nil, nil)
        AppSettings.shared.reportGuide = ""
        AppSettings.shared.briefReplies = Brief.full.rawValue
        Agent.shared.restartWhenIdle()
    }

    // MARK: From a settings file

    /// Each returns what puts the old ones back.
    func replace(lessons new: [Lesson]) -> @MainActor () -> Void {
        let old = lessons
        lessons = new
        return { self.lessons = old }
    }
    /// It has become a rule.
    func drop(_ correction: Correction) {
        corrections.removeAll { $0 == correction }
        Agent.shared.restartWhenIdle()
    }
    func replace(corrections new: [Correction]) -> @MainActor () -> Void {
        let old = corrections
        corrections = new
        return { self.corrections = old }
    }
    func forgetFit() -> @MainActor () -> Void {
        let old = fit
        fit = nil
        return { self.fit = old }
    }

    // MARK: Learning

    /// Writes the guide from most of the answers, checks it on the rest, then writes it again from all of them.
    func learn(ask: @escaping (String) async throws -> String = Teaching.askClaude) async {
        guard !isLearning, lessons.count >= Self.enoughLessons else { return }
        (isLearning, problem) = (true, nil)
        defer { isLearning = false }
        let all = lessons, comments = corrections, held = Self.heldBack(all), shown = all.filter { !held.contains($0) }
        do {
            async let trial = ask(Self.guidePrompt(shown, comments))
            async let plain = ask(Self.choicePrompt(held, guide: nil, examples: []))
            let guide = Self.clean(try await trial)
            guard lessons == all, corrections == comments, !Task.isCancelled else { return }
            async let better = ask(Self.choicePrompt(held, guide: guide, examples: Self.examples(shown)))
            async let final = ask(Self.guidePrompt(all, comments))
            let (before, after) = (Self.matches(try await plain, held), Self.matches(try await better, held)), whole = Self.clean(try await final)
            guard !whole.isEmpty else { throw ToolError.failed("Claude sent back nothing.") }
            guard lessons == all, corrections == comments, !Task.isCancelled else { return }   // the user went on answering or cleared it meanwhile
            fit = Fit(before: before, after: after, of: held.count)
            AppSettings.shared.reportGuide = whole
            AppSettings.shared.briefReplies = Self.brief(all).rawValue
            Agent.shared.restartWhenIdle()
        } catch {
            guard lessons == all, corrections == comments, !Task.isCancelled else { return }
            problem = "Couldn't learn from your answers: \((error as? ToolError)?.message ?? error.localizedDescription)"
        }
    }

    /// Every fifth answer, so each kind of situation is checked.
    static func heldBack(_ lessons: [Lesson]) -> [Lesson] { lessons.enumerated().filter { $0.offset % 5 == 3 && Situation.with($0.element.id) != nil }.map(\.element) }

    /// The user's own words teach the most, then a spread over the rest.
    static func examples(_ lessons: [Lesson]) -> [Lesson] {
        let spoken = lessons.filter { !$0.wanted.isEmpty }
        let own = spoken.filter { lesson in Situation.with(lesson.id)?.choices.contains(lesson.wanted) != true }
        let rest = spoken.filter { !own.contains($0) }, room = max(0, examplesShown - own.count)
        let step = max(1, rest.count / max(1, room))
        return own.suffix(examplesShown) + stride(from: 0, to: rest.count, by: step).prefix(room).map { rest[$0] }
    }

    /// What they chose for the few quick ones; a tie means the longer reply.
    static func brief(_ lessons: [Lesson]) -> Brief {
        let quick = lessons.filter { Situation.quick.contains($0.id) }.map { $0.wanted.isEmpty ? Brief.silent : $0.wanted.split(separator: " ").count == 1 ? .done : .full }
        return [Brief.silent, .done].first { kind in quick.filter { $0 == kind }.count * 2 > quick.count } ?? .full
    }

    // MARK: What Claude is told

    private static func list(_ lessons: [Lesson]) -> String {
        lessons.map { "Asked: \($0.request)\nWhat happened: \($0.facts)\nWanted to hear: \($0.wanted.isEmpty ? "(nothing)" : $0.wanted)" }.joined(separator: "\n\n")
    }
    private static func list(_ corrections: [Correction]) -> String {
        corrections.map { "Asked: \($0.request)\nThe reply was: \($0.reply)\nThe user said: \($0.comment)" }.joined(separator: "\n\n")
    }

    static func guidePrompt(_ lessons: [Lesson], _ corrections: [Correction]) -> String {
        """
        A voice assistant tells its user what it did on their computer. Below is what this user wanted to hear in \(lessons.count) situations. \
        Work out their taste and write a guide the assistant can follow in new situations.

        Say, as far as the examples really show it: how long a report is; which facts are named and which are left out (numbers, names, places, times, causes); \
        what comes first; how failures are told; whether to offer a next step or ask a question; what to mention when they ask what is on the screen; \
        and where their taste changes with the situation. Describe what they do, don't guess at why. At most 110 words, plain sentences, no headings, no examples, no introduction.

        \(list(lessons))\(corrections.isEmpty ? "" : "\n\nCorrections they made to real replies, which count more:\n\n\(list(corrections))")
        """
    }

    static func choicePrompt(_ lessons: [Lesson], guide: String?, examples: [Lesson]) -> String {
        let cases = lessons.enumerated().map { n, lesson in
            let choices = Situation.with(lesson.id)!.choices.enumerated().map { "  \($0 + 1). \($1.isEmpty ? "(say nothing)" : $1)" }.joined(separator: "\n")
            return "Case \(n + 1)\nAsked: \(lesson.request)\nWhat happened: \(lesson.facts)\n\(choices)"
        }.joined(separator: "\n\n")
        return """
        A voice assistant tells its user what it did. For each case choose the report this user would like best.\
        \(guide.map { "\n\nTheir taste: \($0)" } ?? " Nothing is known about their taste, so choose what suits most people.")\
        \(examples.isEmpty ? "" : "\n\nWhat they chose before:\n\n\(list(examples))")

        \(cases)

        Reply with only the numbers of your choices, in order, separated by commas.
        """
    }

    /// How many of Claude's picks are the user's own. Answers in the user's own words can't be picked, so they count as missed both times.
    static func matches(_ reply: String, _ lessons: [Lesson]) -> Int {
        let picks = reply.split { !$0.isNumber }.compactMap { Int($0) }
        return zip(picks, lessons).filter { pick, lesson in
            let choices = Situation.with(lesson.id)?.choices ?? []
            return choices.indices.contains(pick - 1) && choices[pick - 1] == lesson.wanted
        }.count
    }

    private static func clean(_ guide: String) -> String { String(guide.plainText.prefix(guideLimit)) }

    /// Added to Claude's instructions; nil until there is something to say.
    var instructions: String? {
        let guide = AppSettings.shared.reportGuide.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !guide.isEmpty || !corrections.isEmpty else { return nil }
        var parts = ["How this user wants to be told what you did and saw. It replaces the rules above on how long replies are and what they mention, also for `say`; plain text, honesty and asking before risky things stay."]
        if !guide.isEmpty { parts.append(guide) }
        let shown = guide.isEmpty ? [] : Self.examples(lessons)
        if !shown.isEmpty { parts.append("Examples of what they wanted:\n\n" + Self.list(shown)) }
        if !corrections.isEmpty { parts.append("Their latest corrections, which count most:\n\n" + Self.list(corrections)) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Corrections to real replies

    /// "Too long", "next time just say done": about how something was told, not a new task.
    nonisolated static func isCorrection(_ text: String) -> Bool {
        let said = text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard said.count < 160 else { return false }
        return [
            #"^(?:that(?:'s| was| is) |it(?:'s| was) )?(?:way |much |a bit |a little )?too (?:long|short|wordy|detailed|vague|much (?:detail|talking|information))$"#,
            #"^(?:please )?(?:next time|from now on|in (?:the )?future)[, ]+(?:please |just |only |also |always )*(?:say|tell me|mention|don't (?:say|tell me|mention)|do not (?:say|tell me|mention)|never (?:say|mention)|skip the|leave out|be (?:brief|briefer|shorter|short|more (?:brief|concise|specific|detailed)))\b"#,
            #"^(?:please )?(?:say|tell me|mention|don't (?:say|tell me|mention)|be (?:brief|briefer|shorter|more (?:brief|concise|specific|detailed))|keep it (?:short|shorter|brief))\b.*\b(?:next time|from now on|in (?:the )?future)$"#,
            #"^(?:这|这个|刚才)?(?:说得)?(?:太|有点)(?:长|短|啰嗦|详细|简单)了?$"#,
            #"^(?:呢个|啱啱|头先)?(?:讲得)?(?:太|有啲)(?:长|短|啰嗦|详细|简单)(?:喇|啦|咗)?$"#,
            #"^(?:以后|下次)(?:讲|话)(?:得)?(?:短|简单|详细)(?:一)?(?:啲|点)$"#,
            #"^(?:请)?(?:以后|下次)(?:请)?(?:只|别|不要|不用)?(?:说|告诉我|提)(?:得)?(?:短|简短|简单|详细|具体)(?:一)?(?:点|些)?$"#,
            #"^(?:请)?(?:以后|下次)(?:请)?(?:只说|别说|不要说|不用说|别提|不要提).{1,30}$"#,
        ].contains { said.range(of: $0, options: .regularExpression) != nil }
    }

    /// Kept word for word, so it counts from the next request on. The next "Learn" works it into the guide.
    func correct(_ comment: String, request: String, reply: String) {
        corrections = Array((corrections + [Correction(request: String(request.prefix(200)), reply: String(reply.prefix(300)), comment: String(comment.prefix(200)))]).suffix(Self.keptCorrections))
        Agent.shared.restartWhenIdle()
    }

    /// Takes a comment back, or counts it again. `words` are as the log of reactions kept them.
    func set(_ words: String, isKept: Bool, request: String) {
        let others = corrections.filter { Reaction.redacted($0.comment) != words }
        corrections = isKept ? Array((others + [Correction(request: request, reply: "", comment: words)]).suffix(Self.keptCorrections)) : others
        Agent.shared.restartWhenIdle()
    }

    // MARK: Claude and storage

    /// One question to a fresh Claude, without tools.
    static func askClaude(_ prompt: String) async throws -> String {
        guard let claude = ClaudeLocator.find() else { throw ToolError.failed("Claude Code isn't installed.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = AgentJob(id: 0, kind: .claude, task: prompt, folder: nil).arguments
        p.currentDirectoryURL = Agent.workDir
        p.environment = try AppSettings.shared.claudeEnvironment()
        let input = Pipe(), output = Pipe(), errors = Pipe()
        (p.standardInput, p.standardOutput, p.standardError) = (input, output, errors)
        try Task.checkCancellation()
        try p.run()
        let limit = Task { try await Task.sleep(for: .seconds(120)); if p.isRunning { p.terminate() } }
        defer { limit.cancel() }
        let (reply, detail) = await withTaskCancellationHandler {
            await AgentJobs.collect(p, Data(prompt.utf8), input, output, errors)
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
        try Task.checkCancellation()
        guard p.terminationStatus == 0 else { throw ToolError.failed(String((detail.isEmpty ? reply : detail).suffix(200))) }
        return reply
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) { UserDefaults.app.set(try? JSONEncoder().encode(value), forKey: key) }
    private static func load<T: Decodable>(_ key: String) -> T? { UserDefaults.app.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
}
