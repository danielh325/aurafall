import AppKit
import Testing
@testable import Aurafall

@Test func frameMustBeRecentAndPostAction() {
    #expect(LiveFrames.fresh(at: 10.01, after: 10, now: 10.1))
    #expect(!LiveFrames.fresh(at: 9.99, after: 10, now: 10.1))
    #expect(!LiveFrames.fresh(at: 10.01, after: 10, now: 10.2))
    #expect(!LiveFrames.fresh(at: 11, after: 10, now: 10.1))
}

@MainActor @Test func voiceReuseRespectsSoftEndings() {
    let speech: [Float] = [0, 0.3, 0.2]
    #expect(OwnWords.unchanged(speech, speech + [0, 0.00001]))
    #expect(!OwnWords.unchanged(speech, speech + [0, 0.0002]))
    #expect(!OwnWords.unchanged(speech, [0, 0.3, 0.1]))
    #expect(!OwnWords.unchanged(speech, []))
}

@MainActor @Test func liveGuideOnlyAcceptsExplicitQuestions() throws {
    #expect(LiveGuide.question("/live what changed?") == "what changed?")
    #expect(LiveGuide.question("/lively") == nil)
    #expect(LiveGuide.question("what changed?") == nil)
    let events = LiveGuide.events(question: "where?", image: "AA==")
    let bytes = try JSONSerialization.data(withJSONObject: events)
    let payload = String(decoding: bytes, as: UTF8.self)
    #expect(events.count == 2 && payload.contains("input_image") && !payload.contains("input_audio") && !payload.contains("tools"))
    #expect(try LiveGuide.parse(Data(#"{"type":"response.output_text.delta","delta":"Hi"}"#.utf8)) == .delta("Hi"))
    #expect(try LiveGuide.parse(Data(#"{"type":"response.done","response":{"status":"completed"}}"#.utf8)) == .done)
    #expect(throws: URLError.self) { try LiveGuide.parse(Data(#"{"type":"error"}"#.utf8)) }
}

@MainActor @Test func agentWaitsForSelectedResults() {
    let a = AgentJob(id: 1, kind: .claude, task: "a", folder: nil)
    let b = AgentJob(id: 2, kind: .codex, task: "b", folder: nil, state: .failed)
    #expect(AgentJobs.ready([a, b], first: true))
    #expect(!AgentJobs.ready([a, b], first: false))
    #expect(AgentJobs.ready([b], first: false))
    #expect(!AgentJobs.ready([a], first: true))
}

@Test func implicitWindowsNeedContext() {
    func routine(_ args: [String: Any]) -> Routine {
        Routine(request: "tile", steps: [["tool": "window_action", "args": args]], say: "Done")
    }
    #expect(routine([:]).dependsOnFront)
    #expect(!routine(["app": "Notes"]).dependsOnFront)
}

extension SharedAgentTests {
    @MainActor @Test func takeoverReleasesDragAndStopsTyping() async throws {
        var sent = [CGEventType]()
        weak var target: ComputerControl?
        let control = ComputerControl { event in
            sent.append(event.type)
            if event.type == .leftMouseDragged || event.type == .keyUp { target?.interruptInput() }
        }
        target = control
        do {
            try await control.drag(from: .zero, to: CGPoint(x: 30, y: 40))
            Issue.record("Drag did not stop")
        } catch is CancellationError {}
        #expect(sent.suffix(3) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        sent = []
        do {
            try await control.type(String(repeating: "a", count: 100))
            Issue.record("Typing did not stop")
        } catch is CancellationError {}
        #expect(sent == [.keyDown, .keyUp])
    }

    /// Safari can hand a page the release before its press when both come at once. Then a box isn't ticked, and nobody notices.
    @MainActor @Test func aClickHoldsTheButtonAndAlwaysLetsGo() async throws {
        var sent: [(type: CGEventType, at: ContinuousClock.Instant)] = [], whenPressed = {}
        let control = ComputerControl { event in
            guard event.type != .mouseMoved else { return }
            sent.append((event.type, .now))
            if event.type == .rightMouseDown { whenPressed() }
        }
        try await control.click(at: .zero, count: 2)
        #expect(sent.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $0.at.duration(to: $1.at) > .milliseconds(92) })   // the longest that a press has taken to get there
        for isCancelled in [false, true] {   // somebody takes the mouse, or presses Stop
            sent = []
            let click = Task { try await control.click(at: .zero, button: .right, count: 2) }
            whenPressed = { isCancelled ? click.cancel() : control.interruptInput() }
            await #expect(throws: CancellationError.self) { try await click.value }
            #expect(sent.map(\.type) == [.rightMouseDown, .rightMouseUp])
        }
    }

    @MainActor @Test func verifiedBatchSkipsOnlyFastDelay() async throws {
        let settings = AppSettings.shared, old = settings.actionSpeedRaw
        defer { settings.actionSpeedRaw = old }
        settings.actionSpeedRaw = ActionSpeed.fast.rawValue
        try await Tools.$batching.withValue(true) {
            let start = ContinuousClock.now
            for _ in 0..<5 { _ = try await Tools.actionResult("verified", verified: true) }
            let fast = start.duration(to: .now)
            let slowStart = ContinuousClock.now
            for _ in 0..<5 { _ = try await Tools.actionResult("pending") }
            let normal = slowStart.duration(to: .now)
            print("SETTLE five verified \(fast), five unverified \(normal)")
            #expect(fast < normal)
            #expect(normal >= .milliseconds(600))
        }
    }
}

extension SharedAgentTests {
    @MainActor @Test func replyHandoffIsScopedToOnePhone() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let first = try scene.pair(), other = try scene.pair("Other")
        scene.session.reply = "Ready for review"
        scene.session.phase = .confirming("Wait")
        #expect(!scene.link.shareLastReply(with: first.id))
        scene.session.phase = .idle
        #expect(!scene.link.shareLastReply(with: UUID()))
        #expect(scene.link.shareLastReply(with: first.id))
        #expect(scene.link.state(for: first.id)["reply"] as? String == "Ready for review")
        #expect(scene.link.state(for: other.id)["reply"] is NSNull)
    }

    @MainActor @Test func oldBatchCannotResumeAfterTakeover() async {
        let run = StepRun()
        ComputerControl.shared.interruptInput()
        run.add([["tool": "set_status", "args": ["label": "stale"]]])
        await run.finish()
        #expect(run.failed && run.interrupted && run.log.isEmpty)
    }
}

@Test func longLabelsKeepTheOriginalVisiblePrefix() {
    for text in [String(repeating: "a", count: 80) + "    ", "  hello\nthere",
                 String(repeating: "汉字 🪂\n", count: 5000),
                 String(repeating: " ", count: 1000) + "notes",
                 String(repeating: "👨‍👩‍👧‍👦", count: 80) + "\n\t",
                 String(repeating: "x", count: 80) + "     end",
                 String(repeating: "a\r\n", count: 100)] {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let expected = one.count > 80 ? String(one.prefix(80)) + "…" : one
        #expect(UIElementInfo.trim(text) == expected)
    }
}

@Test func orderingKeepsStableTiesAndTheSameVisibleSubset() {
    var elements: [(info: UIElementInfo, element: Int)] = []
    for i in 0..<400 {
        let item = UIElementInfo(role: i % 2 == 0 ? "AXButton" : "AXStaticText", name: "item", value: "",
            frame: CGRect(x: i % 5, y: i % 30, width: 30, height: 14), enabled: i % 3 != 0, layer: i % 7 == 0 ? "menu" : nil)
        elements.append((item, i))
    }
    func key(_ index: Int) -> (Int, Int, Int, Int) {
        let info = elements[index].info
        let group = (info.layer == nil ? 3 : 0) + (info.actionable ? (info.enabled ? 0 : 1) : 2)
        return (group, (index % 30) / 8, index % 5, index)
    }
    let expected = elements.indices.sorted { key($0) < key($1) }
    for cap in [0, 1, 60, 400, 500] {
        let result = UIElementOrdering.ordered(elements, limit: cap)
        #expect(result.items.map(\.element) == Array(expected.prefix(cap)))
        #expect(result.truncated == (cap < elements.count))
    }
}

@MainActor @Test func shortWaitsBackOffWhenTheAppIsSlow() {
    #expect(Tools.pollInterval(index: 0, readTime: 0.005) == 0.035)
    #expect(Tools.pollInterval(index: 1, readTime: 0.005) == 0.065)
    #expect(Tools.pollInterval(index: 2, readTime: 0.005) == 0.15)
    #expect(Tools.pollInterval(index: 0, readTime: 0.1) == 0.15)
}

extension SharedAgentTests {
    @MainActor @Test func fastInputPreservesCharactersAndReleasesKeys() async throws {
        var events = [CGEventType](), output = ""
        let control = ComputerControl { event in
            events.append(event.type)
            if event.type == .keyDown {
                var length = 0
                var units = [UniChar](repeating: 0, count: 128)
                event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
                output += String(decoding: units.prefix(length), as: UTF16.self)
            }
        }
        let text = String(repeating: "123456789012345🪂中文", count: 4)
        try await control.type(text)
        #expect(text == output)
        #expect(events == Array(repeating: [CGEventType.keyDown, .keyUp], count: 5).flatMap { $0 })
    }
}

@MainActor @Test func slowMandarinRenderingYieldsToPhone() async throws {
    let quick = try await ChineseVoice.boundedRead("你好", timeout: .seconds(2)) { _ in [0.25] }
    #expect(quick == [0.25])
    do {
        _ = try await ChineseVoice.boundedRead("你好", timeout: .milliseconds(10)) { _ in
            try await Task.sleep(for: .seconds(10))
            return [0.5]
        }
        Issue.record("The slow voice won the race")
    } catch ToolError.failed(let reason) {
        #expect(reason == "Use the phone voice")
    }
}
