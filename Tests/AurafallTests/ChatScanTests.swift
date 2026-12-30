import AppKit
import Foundation
import Testing
@testable import Aurafall

private func chat(_ title: String, _ state: SeenChat.State, key: String? = nil, app: ChatApp = .claude, isLasting: Bool = true, host: String? = "com.anthropic.claudefordesktop") -> SeenChat {
    SeenChat(app: app, key: key ?? title, hasLastingKey: isLasting, agent: app.name, place: .desktop, title: title, state: state, host: host)
}

// MARK: The ledger

@Test func onlyChatsSeenAtWorkAreRecorded() {
    var ledger = ChatLedger()
    #expect(ledger.take(.chats([chat("Old", .ended(.finished)), chat("Resting", .quiet), chat("Rome", .running)])).isEmpty)
    #expect(ledger.running.map(\.title) == ["Rome"])
    let endings = ledger.take(.chats([chat("Old", .ended(.finished)), chat("Rome", .ended(.finished))]))
    #expect(endings.map(\.chat.title) == ["Rome"] && endings[0].outcome == .finished)
    #expect(ledger.take(.chats([chat("Rome", .ended(.finished))])).isEmpty)   // once
    _ = ledger.take(.chats([chat("Rome", .running)]))
    #expect(ledger.take(.chats([chat("Rome", .ended(.cancelled))])).map(\.outcome) == [.cancelled])   // and again for the next answer
}

@Test func waitingForTheUserIsNotTheEnd() {
    var ledger = ChatLedger()
    _ = ledger.take(.chats([chat("Rome", .running)]))
    for _ in 0..<50 { #expect(ledger.take(.chats([chat("Rome", .waiting)])).isEmpty) }
    #expect(ledger.take(.chats([chat("Rome", .running)])).isEmpty)
    #expect(ledger.take(.chats([chat("Rome", .ended(.finished))])).count == 1)
}

@Test func anInputPauseIsAnnouncedOnceAndThenTheChatCanFinish() {
    var ledger = ChatLedger()
    func see(_ state: SeenChat.State) -> [AgentAlert.Outcome] {
        ledger.take(.chats([chat("Rome", state)])).map(\.outcome)
    }
    #expect(see(.needsInput(.question)) == [.needsInput(.question)])
    #expect(see(.waiting).isEmpty)
    #expect(see(.quiet).isEmpty)
    #expect(see(.needsInput(.question)).isEmpty)
    #expect(see(.running).isEmpty)
    #expect(see(.needsInput(.approval)) == [.needsInput(.approval)])
    #expect(see(.needsInput(.approval)).isEmpty)
    #expect(see(.ended(.finished)) == [.finished])
    #expect(see(.ended(.finished)).isEmpty)
    #expect(see(.ended(.needsInput(.question))).isEmpty)   // an old reply was already there
    #expect(see(.running).isEmpty)
    #expect(see(.ended(.needsInput(.question))) == [.needsInput(.question)])
}

@Test func aClippedTitleCanUseAFullTitleForTheSameChat() {
    var ledger = ChatLedger()
    _ = ledger.take(.chats([chat("Trip to Rome", .running, key: "same")]))
    let question = ledger.take(.chats([chat("Trip to Ro…", .needsInput(.question), key: "same")]))
    #expect(question.map(\.chat.title) == ["Trip to Rome"])
    let finish = ledger.take(.chats([chat("Tax re…", .ended(.finished), key: "same")]))
    #expect(finish.map(\.chat.title) == ["Tax re…"])   // this isn't the previous full title
}

@Test func whatIsLostFromViewIsNeverCalledFinished() {
    // Gone from the list, or resting without a word about how it ended.
    for later in [[], [chat("Rome", .quiet)]] {
        var ledger = ChatLedger()
        _ = ledger.take(.chats([chat("Rome", .running)]))
        for _ in 1..<ChatLedger.doubtLimit { #expect(ledger.take(.chats(later)).isEmpty) }
        #expect(ledger.take(.chats(later)).map(\.outcome) == [.unconfirmed])
        #expect(ledger.running.isEmpty)
    }
    var ledger = ChatLedger()
    _ = ledger.take(.chats([chat("Rome", .running)]))
    _ = ledger.take(.chats([]))
    _ = ledger.take(.chats([chat("Rome", .running)]))   // it was only being redrawn
    for _ in 1..<ChatLedger.doubtLimit { #expect(ledger.take(.chats([])).isEmpty) }

    // A window that can't be read for a while says nothing.
    ledger = ChatLedger()
    _ = ledger.take(.chats([chat("Rome", .running)]))
    for _ in 1..<ChatLedger.blindLimit { #expect(ledger.take(.unreadable).isEmpty) }
    #expect(ledger.take(.chats([chat("Rome", .ended(.finished))])).map(\.outcome) == [.finished])
    _ = ledger.take(.chats([chat("Rome", .running)]))
    for _ in 1..<ChatLedger.blindLimit { _ = ledger.take(.unreadable) }
    #expect(ledger.take(.unreadable).map(\.outcome) == [.unconfirmed])

    // The app was closed in the middle of it.
    _ = ledger.take(.chats([chat("Rome", .running)]))
    #expect(ledger.take(.closed).map(\.outcome) == [.unconfirmed])
    #expect(ledger.take(.closed).isEmpty)
}

@Test func itLooksEveryFiveSecondsAndGivesUpAfterTheSameTimeAsEver() {
    #expect(ChatScan.every == .seconds(5))
    #expect([ChatLedger.doubtLimit, ChatLedger.blindLimit, ChatReaders.elsewhereLimit, ChatLedger.lookLimit].map { $0 * ChatLedger.every } == [30, 600, 600, 12 * 3600])
}

@Test func nothingIsFollowedForEver() {
    var ledger = ChatLedger(), endings: [ChatLedger.Ending] = []
    for _ in 0..<(ChatLedger.lookLimit + 50) { endings += ledger.take(.chats([chat("Stuck", .running)])) }
    #expect(endings.map(\.outcome) == [.unconfirmed])
    _ = ledger.take(.chats([chat("Stuck", .ended(.finished))]))
    _ = ledger.take(.chats([chat("Stuck", .running)]))
    #expect(ledger.take(.chats([chat("Stuck", .ended(.finished))])).count == 1)
}

@Test func aNewNameIsStillTheSameChat() {
    // With an address of its own the title doesn't matter.
    var ledger = ChatLedger()
    _ = ledger.take(.chats([chat("New chat", .running, key: "1")]))
    #expect(ledger.take(.chats([chat("Trip to Rome", .ended(.finished), key: "1")])).map(\.chat.title) == ["Trip to Rome"])

    func row(_ title: String, _ state: SeenChat.State) -> SeenChat { chat(title, state, app: .harness, isLasting: false) }
    ledger = ChatLedger()
    _ = ledger.take(.chats([row("New chat", .running), row("Old", .quiet)]))
    #expect(ledger.take(.chats([row("Trip to Rome", .running), row("Old", .quiet)])).isEmpty)
    #expect(ledger.running.map(\.title) == ["Trip to Rome"])
    #expect(ledger.take(.chats([row("Trip to Rome", .ended(.finished)), row("Old", .quiet)])).map(\.chat.title) == ["Trip to Rome"])

    // A finished chat with an unknown name may only have come into view, so it proves nothing.
    _ = ledger.take(.chats([row("Trip to Rome", .running)]))
    var endings: [ChatLedger.Ending] = []
    for _ in 0..<ChatLedger.doubtLimit { endings += ledger.take(.chats([row("Something else", .ended(.finished))])) }
    #expect(endings.map(\.outcome) == [.unconfirmed] && endings.map(\.chat.title) == ["Trip to Rome"])
}

@Test func twoChatsCanHaveTheSameTitle() {
    func row(_ state: SeenChat.State) -> SeenChat { chat("New chat", state, app: .harness, isLasting: false) }
    var ledger = ChatLedger()
    _ = ledger.take(.chats([row(.running), row(.ended(.finished)), row(.running)]))
    #expect(ledger.running.count == 2)
    #expect(ledger.take(.chats([row(.ended(.finished)), row(.ended(.finished)), row(.running)])).map(\.outcome) == [.finished])
    #expect(ledger.running.count == 1)
    #expect(ledger.take(.chats([row(.ended(.finished)), row(.ended(.finished)), row(.ended(.finished))])).map(\.outcome) == [.finished])
    // The one at work rests without a word, next to an older one that had finished: that isn't its mark.
    ledger = ChatLedger()
    _ = ledger.take(.chats([row(.running), row(.ended(.finished))]))
    #expect(ledger.take(.chats([row(.quiet), row(.ended(.finished))])).isEmpty)
}

// MARK: What windows say

private func part(_ role: String, _ depth: Int, _ label: String = "", value: String = "", url: String? = nil, classes: String = "") -> WindowPart {
    WindowPart(role: role, depth: depth, label: label, value: value, url: url.flatMap(URL.init), classes: classes)
}

@Test func claudesListIsRead() throws {
    func row(_ title: String, _ label: String, _ id: String) -> [WindowPart] {
        [part("AXLink", 5, label, url: "https://claude.ai/chat/\(id)"), part("AXStaticText", 6, value: title), part("AXPopUpButton", 5, "More options for \(title)")]
    }
    let parts = [part("AXWindow", 0, "Claude"), part("AXWebArea", 1, "Rome - Claude", url: "https://claude.ai/chat/b2"), part("AXLink", 5, "Report", url: "https://claude.ai/artifact/x")]
        + row("Trip", "Trip Running", "a1") + row("Rome", "Rome Unread response", "b2") + row("Running shoes", "Running shoes", "c3") + row("旅行", "旅行 正在运行", "d4") + row("Tax", "Tax Needs approval", "e5")
    let chats = try #require(ChatSidebar.claude(parts))
    #expect(chats.map(\.title) == ["Trip", "Rome", "Running shoes", "旅行", "Tax"])
    #expect(chats.map(\.state) == [.running, .ended(.finished), .quiet, .running, .needsInput(.approval)])
    #expect(chats[0].key == "claude.ai/chat/a1" && ChatSidebar.claude([part("AXWindow", 0)]) == nil)
    let view = OpenView(app: "com.anthropic.claudefordesktop", window: "Claude", parts: parts)
    #expect(chats.map(view.shows) == [false, true, false, false, false])
}

@Test func theHarnessListIsRead() throws {
    func row(_ texts: String..., selected: Bool = false) -> [WindowPart] {
        [part("AXRow", 5, texts.joined(separator: " "), classes: "JoiKIa_sessionRow" + (selected ? " JoiKIa_selected" : ""))] + texts.map { part("AXStaticText", 6, value: $0) }
    }
    let parts = [part("AXRow", 5, "Workspace", classes: "JoiKIa_projectRow"), part("AXStaticText", 6, value: "Workspace")]
        + row("Completed", "Trip to Rome", "3d") + row("Running", "Tax", "1m") + row("Fix the tests", "2h", selected: true) + row("Waiting for approval", "Shop", "Approval") + row("Running", "3d")
        + row("运行中", "旅行", "刚刚") + row("Completed", "2 subagents running", "Poem", "1h") + row("Running", "Letter") + row("Needs work", "4d")
    let chats = try #require(ChatSidebar.harness(parts))
    #expect(chats.map(\.title) == ["Trip to Rome", "Tax", "Fix the tests", "Shop", "Running", "旅行", "Poem", "Letter", "Needs work"])
    #expect(chats.map(\.state) == [.ended(.finished), .running, .quiet, .needsInput(.approval), .quiet, .running, .running, .running, .quiet])
    #expect(ChatSidebar.state("Waiting for answer") == .needsInput(.question))
    #expect(ChatSidebar.state("计划待审") == .needsInput(.approval))
    #expect(ChatSidebar.state("Needs input") == .needsInput(.input))
    #expect(OpenView(app: "com.deepseek.dsh", window: "", parts: parts).shows(chats[2]) && !OpenView(app: "com.deepseek.dsh", window: "", parts: parts).shows(chats[1]))
}

@Test func theOpenChatGPTChatIsFollowed() {
    typealias Sample = ChatProgress.Sample
    var known: [String: (chat: SeenChat, elsewhere: Int)] = [:]
    func see(_ title: String, _ said: Int, _ answered: Bool, _ generating: Bool) -> [SeenChat] {
        ChatReaders.follow(&known, seeing: Sample(conversation: title, generating: generating, responseControls: 3, turns: [.init(said: 1, answered: true), .init(said: said, answered: answered)]))
    }
    #expect(see("Rome", 2, true, false).isEmpty)   // was over already
    let first = see("ChatGPT", 7, false, true), named = see("Tax", 7, false, true)
    #expect(first.map(\.state) == [.running] && named.first?.key == first.first?.key && named.first?.title == "Tax")
    // Another chat is opened, and one asked there too.
    #expect(see("Rome", 2, true, false).map(\.state) == [.waiting])
    #expect(Set(see("Rome", 3, false, true).map(\.title)) == ["Tax", "Rome"])
    #expect(see("Tax", 7, true, false).first { $0.title == "Tax" }?.state == .ended(.finished))
    #expect(see("Rome", 3, false, false).map(\.state) == [.quiet])   // stopped: no buttons under it
    known = [:]
    _ = see("Tax", 7, false, true)
    var states: [SeenChat.State] = []
    for _ in 0..<(ChatReaders.elsewhereLimit + 10) { states += see("Rome", 2, true, false).map(\.state) }
    #expect(states.filter { $0 == .quiet }.count == ChatLedger.doubtLimit && known.isEmpty)
}

@Test func askingOnWhileChatGPTAnswersIsStillOneChat() {
    typealias Sample = ChatProgress.Sample
    var known: [String: (chat: SeenChat, elsewhere: Int)] = [:]
    func see(_ title: String, _ turns: [(said: Int, answered: Bool)], generating: Bool) -> [SeenChat] {
        ChatReaders.follow(&known, seeing: Sample(conversation: title, generating: generating, responseControls: 3, turns: turns.map { .init(said: $0.said, answered: $0.answered) }), in: "com.example.chat")
    }
    let first = see("Tax", [(1, true), (7, false)], generating: true), next = see("Tax", [(7, false), (8, false)], generating: true)
    #expect(next.map(\.state) == [.running] && next.first?.key == first.first?.key && next.first?.host == "com.example.chat")
    #expect(see("Tax", [(7, true), (8, true)], generating: false).map(\.state) == [.ended(.finished)] && known.isEmpty)
    // The same words said in another chat don't make it this one.
    _ = see("Tax", [(9, false)], generating: true)
    #expect(Set(see("Rome", [(9, true), (10, false)], generating: true).map(\.title)) == ["Tax", "Rome"])
}

@Test func theOpenTabInOrcaIsKnown() {
    let parts = [part("AXWebArea", 1, "Orca"), part("AXButton", 3, "Fix the login page Working", classes: "w-full bg-pill-active-bg text-tab-active"), part("AXStaticText", 4, value: "Fix the login page"),
                 part("AXButton", 3, "Write docs", classes: "w-full")]
    let view = OpenView(app: ClaudeCodeRecords.orca, window: "Orca", parts: parts)
    #expect(view.shows(chat("Fix the login page", .running, app: .orca, host: ClaudeCodeRecords.orca)) && !view.shows(chat("Write docs", .running, app: .orca, host: ClaudeCodeRecords.orca)))
    #expect(!view.shows(chat("Fix the login page", .running)))   // of another app
    #expect(!view.shows(chat("", .running, app: .orca, host: ClaudeCodeRecords.orca)))
}

@Test func orcaTellsStatesApart() throws {
    let json = #"{"orcaSessionId":"010E8F17-02F9-4911-9EDD-653F8F60547C","kind":"chat","agent":"claude","state":"%","workspace":"main","repo":"Jarvis","title":"Fix it","updatedAt":1798399904471}"#
    func seen(_ state: String, _ outcome: AgentAlert.Outcome = .finished) throws -> SeenChat { try #require(JSONDecoder().decode(ChatReaders.OrcaAgent.self, from: Data(json.replacing("%", with: state).utf8)).seen { outcome }) }
    #expect(try seen("working").state == .running && seen("blocked").state == .needsInput(.input) && seen("waiting").state == .needsInput(.input) && seen("done").state == .ended(.finished) && seen("asleep").state == .quiet)
    #expect(try seen("done", .cancelled).state == .ended(.cancelled) && seen("done").place == .orca("Jarvis main"))
    #expect(try JSONDecoder().decode(ChatReaders.OrcaAgent.self, from: Data(#"{"paneKey":"p","agent":"codex","state":"working"}"#.utf8)).seen { .finished }?.agent == "Codex")   // without a repository or an ID
    #expect(ChatReaders.agreed([]) == .finished && ChatReaders.agreed([.failed, .failed]) == .failed && ChatReaders.agreed([.finished, .cancelled]) == .unconfirmed)
    // One chat outside a project once kept all of them from being listed.
    let outside = json.replacing(#""repo":"Jarvis","#, with: ""), chat = try JSONDecoder().decode(OrcaChats.Chat.self, from: Data(outside.utf8))
    #expect(chat.place == "main" && chat.address == "orca_session_id:010e8f17-02f9-4911-9edd-653f8f60547c")
}

// MARK: Records

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func claudeCodeRecordsAreRead() throws {
    let home = try folder()
    defer { try? FileManager.default.removeItem(at: home) }
    for sub in ["sessions", "projects/a", "projects/b"] { try FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true) }
    func session(_ id: String, _ pid: Int, _ status: String, _ entry: String) throws {
        try Data(#"{"pid":\#(pid),"sessionId":"\#(id)","name":"Chat \#(id)","status":"\#(status)","entrypoint":"\#(entry)","statusUpdatedAt":1798397583180}"#.utf8).write(to: home.appendingPathComponent("sessions/\(pid).json"))
    }
    func say(_ id: String, _ lines: [String]) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: home.appendingPathComponent("projects/b/\(id).jsonl")) }
    try session("app", 10, "busy", "claude-desktop"); try session("term", 20, "busy", "cli"); try session("asks", 21, "waiting", "cli")
    try session("orca", 30, "busy", "orca"); try session("inOrca", 31, "busy", "cli"); try session("program", 22, "busy", "sdk-cli"); try session("mine", 41, "busy", "cli"); try session("dead", 99, "busy", "cli")
    let tree = ProcessTree(parents: [10: 1, 20: 2, 21: 2, 22: 2, 2: 3, 30: 5, 31: 5, 41: 40, 3: 1, 5: 1, 40: 1], names: [:])
    let open = OpenApps(bundles: [10: "com.anthropic.claudefordesktop", 3: "com.apple.Terminal", 5: ClaudeCodeRecords.orca, 40: "local.jarvis.app"], tree: tree, me: 40)
    let records = ClaudeCodeRecords(home: home)
    func read() -> [String: SeenChat] { if case .chats(let chats) = records.read(open) { Dictionary(uniqueKeysWithValues: chats.map { ($0.key, $0) }) } else { [:] } }
    let seen = read()
    #expect(Set(seen.keys) == ["app", "term", "asks"])   // Orca's own are told by Orca; programs, Jarvis's and dead ones don't count
    #expect(seen["app"]?.app == .claude && seen["app"]?.state == .running && seen["app"]?.title == "Chat app")
    #expect(seen["term"]?.app == .terminal && seen["term"]?.host == "com.apple.Terminal" && seen["asks"]?.state == .waiting)

    let answer = #"{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Done."}]}}"#
    let tool = #"{"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use"}]}}"#
    let stop = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
    let error = #"{"type":"assistant","isApiErrorMessage":true,"message":{"role":"assistant","stop_reason":"stop_sequence","content":[{"type":"text","text":"API Error"}]}}"#
    let helper = #"{"type":"assistant","isSidechain":true,"message":{"role":"assistant","stop_reason":"tool_use","content":[]}}"#, other = #"{"type":"last-prompt","message":"x"}"#
    let ask = #"{"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion","id":"q1"}]}}"#
    let selection = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q1"}]}}"#
    try say("asks", [ask, helper])
    #expect(read()["asks"]?.state == .needsInput(.question))
    try say("asks", [ask, selection])
    #expect(read()["asks"]?.state == .waiting)
    try session("term", 20, "idle", "cli")
    let clarify = answer.replacingOccurrences(of: "Done.", with: "Could you clarify the format?")
    for (lines, outcome) in [([tool, answer, other], AgentAlert.Outcome.finished), ([answer, tool, stop, other], .cancelled), ([error, other], .failed), ([answer, tool], .unconfirmed), ([answer, helper], .finished), ([clarify], .needsInput(.question)), ([], .unconfirmed)] {
        try say("term", lines)
        #expect(read()["term"]?.state == .ended(outcome), "\(outcome)")
    }
    #expect(records.ending(of: "nobody") == .unconfirmed)

    // Read again only once the file has changed.
    let file = home.appendingPathComponent("projects/b/term.jsonl"), day = Date(timeIntervalSince1970: 1_798_397_583)
    func write(_ line: String, at date: Date) throws { try say("term", [line]); try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
    let asLong = answer.replacingOccurrences(of: "end_turn", with: "max_tokens").replacingOccurrences(of: "Done.", with: "Don")
    #expect(asLong.utf8.count == answer.utf8.count)
    try write(answer, at: day)
    #expect(records.ending(of: "term") == .finished)
    try write(asLong, at: day)
    #expect(records.ending(of: "term") == .finished)
    try write(asLong, at: day + 1)
    #expect(records.ending(of: "term") == .failed)
    try FileManager.default.moveItem(at: file, to: home.appendingPathComponent("projects/a/term.jsonl"))
    #expect(records.ending(of: "term") == .failed)
    guard case .closed = ClaudeCodeRecords(home: home.appendingPathComponent("none")).read(open) else { Issue.record("Claude Code isn't there"); return }
}

@Test func codexRecordsAreRead() throws {
    let home = try folder(), day = home.appendingPathComponent("sessions/2026/12/27")
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    func add(_ id: String, _ line: String) throws {
        let url = day.appendingPathComponent("rollout-\(id).jsonl")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }
    func begin(_ id: String, from: String, source: String = #""vscode""#, more: String = "") throws { try add(id, #"{"type":"session_meta","payload":{"id":"\#(id)","originator":"\#(from)","source":\#(source)\#(more),"base_instructions":"\#(String(repeating: "x", count: 100_000))"}}"# + "\n") }
    func event(_ type: String, _ more: String = "") -> String { #"{"timestamp":"2026-12-27T19:00:00.000Z","type":"event_msg","payload":{"type":"\#(type)"\#(more)}}"# + "\n" }
    try begin("work", from: "codex_work_desktop"); try begin("cli", from: "codex_cli_rs", source: #""cli""#); try begin("orca", from: "orca_desktop"); try begin("job", from: "codex_exec", source: #""exec""#)
    try begin("helper", from: "codex_work_desktop", source: #"{"subagent":{"other":"guardian"}}"#); try begin("child", from: "codex_work_desktop", more: #","parent_thread_id":"work""#)
    for id in ["work", "cli", "orca", "job", "helper", "child"] { try add(id, event("task_started")) }
    try Data(#"{"id":"work","thread_name":"Old name"}"#.utf8 + Data("\n".utf8) + Data(#"{"id":"work","thread_name":"Trip"}"#.utf8) + Data("\n".utf8)).write(to: home.appendingPathComponent("session_index.jsonl"))
    let gpt = "com.openai.codex", tree = ProcessTree(parents: [7: 6, 6: 1, 9: 1], names: [7: "codex", 6: "Terminal"])
    let open = OpenApps(bundles: [9: gpt, 6: "com.apple.Terminal"], tree: tree, me: 1000), records = CodexRecords(home: home)
    func read(_ open: OpenApps) -> [String: SeenChat] { if case .chats(let chats) = records.read(open) { Dictionary(uniqueKeysWithValues: chats.map { ($0.key, $0) }) } else { [:] } }
    let seen = read(open)
    #expect(Set(seen.keys) == ["work", "cli"] && seen["work"]?.title == "Trip" && seen["work"]?.app == .chatGPT && seen["cli"]?.app == .terminal)
    #expect(seen.values.allSatisfy { $0.state == .running })
    try add("work", #"{"type":"event_msg","payload":{"type":"agent_message","message":"it wrote task_complete, but isn't"}}"# + "\n")
    #expect(read(open)["work"]?.state == .running)
    let whole = event("task_complete", #","last_agent_message":"Done""#)
    try add("work", String(whole.prefix(60)))   // half a line
    #expect(read(open)["work"]?.state == .running)
    try add("work", String(whole.dropFirst(60)))
    #expect(read(open)["work"]?.state == .ended(.finished))
    try add("work", event("task_started")); try add("cli", event("turn_aborted"))
    #expect(read(open)["work"]?.state == .running && read(open)["cli"]?.state == .ended(.cancelled))
    try add("work", event("task_complete", #","error":{"message":"limit"}"#))
    #expect(read(open)["work"]?.state == .ended(.failed))
    try add("orca", event("turn_aborted"))
    let time = try Date("2026-12-27T19:00:05Z", strategy: .iso8601)
    #expect(records.endings(from: "orca_desktop", near: time, within: 15) == [.cancelled] && records.endings(from: "orca_desktop", near: time + 60, within: 15).isEmpty)
    // In a terminal inside Orca it is Orca's, and without the app there is nothing at work.
    #expect(Set(read(OpenApps(bundles: [6: ClaudeCodeRecords.orca], tree: tree, me: 1000)).keys).isEmpty)

    // Cut off long ago: it isn't at work, whatever the file says.
    let old = try folder(), file = old.appendingPathComponent("sessions/rollout-old.jsonl")
    defer { try? FileManager.default.removeItem(at: old) }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: day.appendingPathComponent("rollout-helper.jsonl"), to: old.appendingPathComponent("x"))
    try Data((#"{"type":"session_meta","payload":{"id":"old","originator":"codex_work_desktop","source":"vscode"}}"# + "\n" + event("task_started")).utf8).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: file.path)
    guard case .chats(let none) = CodexRecords(home: old).read(open), none.isEmpty else { Issue.record("an old turn counted"); return }
}

@Test func makingAChatShorterIsNoAnswer() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), folder = home.appendingPathComponent("projects/one")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(), records = ClaudeCodeRecords(home: home), stamp = now.addingTimeInterval(-2).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let answer = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Built."}]}}"#
    let compact = #"{"type":"system","subtype":"compact_boundary","timestamp":"\#(stamp)"}"#, summary = #"{"type":"user","message":{"content":"This session is being continued"}}"#
    func write(_ lines: String...) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("a.jsonl")) }
    try write(answer, compact, summary)
    #expect(records.wasCompacted(near: now) && !records.wasCompacted(near: now.addingTimeInterval(60)) && !records.wasCompacted(near: now.addingTimeInterval(-60)))
    try write(answer, compact, summary, answer)   // it became too long in the middle of the work, and then it answered
    #expect(!records.wasCompacted(near: now))
    try write(answer)
    #expect(!records.wasCompacted(near: now))
}

@Test func chatGPTsOwnQuestionsAreNoticed() {
    func line(_ json: String) -> CodexRecords.Turn? { CodexRecords.turn(Data(json.utf8)) }
    let asked = line(#"{"timestamp":"2026-12-29T00:28:08.123Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","arguments":"{\"questions\":[{\"title\":\"Can you attach it?\"}]}"}}"#)
    #expect(asked?.state == .needsInput(.question) && asked?.at != .distantPast)
    #expect(line(#"{"timestamp":"2026-12-29T00:28:08.123Z","type":"event_msg","payload":{"type":"task_started"}}"#)?.state == .running)
    // Somebody only wrote about it.
    #expect(line(#"{"timestamp":"2026-12-29T00:28:08Z","type":"response_item","payload":{"type":"message","name":"x","content":"\"request_user_input_async\""}}"#) == nil)

    var ledger = ChatLedger()
    func look(_ state: SeenChat.State, _ asked: Double? = nil) -> [AgentAlert.Outcome] {
        ledger.take(.chats([SeenChat(app: .chatGPT, key: "1", agent: "ChatGPT", place: .desktop, title: "Avatar", state: state, askedAt: asked.map(Date.init(timeIntervalSince1970:)))])).map(\.outcome)
    }
    #expect(look(.running).isEmpty)
    #expect(look(.needsInput(.question), 10) == [.needsInput(.question)] && look(.needsInput(.question), 10).isEmpty)
    #expect(look(.needsInput(.question), 20) == [.needsInput(.question)])   // it went on, and asks something else
    #expect(look(.ended(.finished)) == [.finished])
}

@Test func programsAreTracedToTheirApp() {
    let tree = ProcessTree.now(), me = ProcessInfo.processInfo.processIdentifier
    #expect(tree.line(of: me).first == me && tree.line(of: me).count > 1 && tree.names[me]?.isEmpty == false)
    #expect(OpenApps(bundles: [:], tree: tree, me: me).host(of: me) == nil)
}

// MARK: Telling

extension SharedAgentTests {
    @MainActor private final class Scene {
        let scan = ChatScan(), settings = AppSettings.shared
        var readings: [ChatScan.Source: ChatLedger.Reading] = [:], told: [(text: String, phone: UUID?)] = [], view: OpenView?, isAtMac = true, touched = 1.0, phone: (id: UUID, isListening: Bool)?, followed: Set<String> = [], looked: [ChatScan.Source] = []
        var now = Date()
        private let before: (Bool, Set<ChatApp>)

        init() {
            before = (AppSettings.shared.watchChats, AppSettings.shared.watchedChatApps)
            (settings.watchChats, settings.watchedChatApps) = (true, Set(ChatApp.allCases))
            scan.hands.now = { [unowned self] in now }
            scan.hands.read = { [unowned self] in looked.append($0); return readings[$0] ?? .closed }
            scan.hands.view = { [unowned self] in view }
            scan.hands.isAtMac = { [unowned self] in isAtMac }
            scan.hands.lastTouch = { [unowned self] in touched }
            scan.hands.phone = { [unowned self] in phone }
            scan.hands.isFollowed = { [unowned self] in followed.contains($0.key) }
            scan.hands.announce = { [unowned self] in told.append(($0.text, $1)) }
        }
        func end() { (settings.watchChats, settings.watchedChatApps) = before }
        /// With the second look that a finished chat waits for.
        func see(_ source: ChatScan.Source, _ chats: SeenChat...) async {
            await look(source, chats)
            if chats.contains(where: { $0.state == .ended(.finished) }) { await look(source, chats) }
        }
        func look(_ source: ChatScan.Source, _ chats: [SeenChat]) async { readings[source] = .chats(chats); await scan.step(); now += 5 }
    }

    @MainActor @Test func allSwitchesAreOffAtFirst() async {
        let fresh = UserDefaults(suiteName: "chat-switches-\(UUID())")!
        #expect(!fresh.bool(forKey: "watchChats") && fresh.string(forKey: "watchedChatApps") == nil)
        #expect(!AppSettings.shared.watchChats && AppSettings.shared.watchedChatApps.isEmpty)
        let scene = Scene()
        defer { scene.end() }
        scene.settings.watchedChatApps = []
        await scene.see(.claudeWindow, chat("Rome", .running))
        scene.settings.watchedChatApps = [.orca]
        await scene.see(.claudeWindow, chat("Rome", .running))
        #expect(scene.looked == [.orca] && scene.scan.recorded.isEmpty)   // apps that are off aren't even looked at
        scene.settings.watchedChatApps = [.claude]
        scene.readings = [:]
        // Claude Code in a terminal is written down in the same place, but has its own switch.
        await scene.see(.claudeCode, chat("Rome", .running, key: "1"), chat("Tests", .running, key: "2", app: .terminal))
        #expect(scene.scan.recorded.map(\.title) == ["Rome"])
        // Turned off meanwhile, it is forgotten.
        scene.settings.watchChats = false
        await scene.see(.claudeCode, chat("Rome", .ended(.finished), key: "1"))
        scene.settings.watchChats = true
        await scene.see(.claudeCode, chat("Rome", .ended(.finished), key: "1"))
        #expect(scene.told.isEmpty)
    }

    @MainActor @Test func aFinishedChatIsToldOnce() async {
        let scene = Scene()
        defer { scene.end() }
        await scene.see(.claudeWindow, chat("Trip to Rome", .running), chat("Tax", .ended(.finished)))
        #expect(scene.told.isEmpty)
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)), chat("Tax", .ended(.finished)))
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)))
        #expect(scene.told.map(\.text) == ["Claude in the desktop app finished the task “Trip to Rome”."] && scene.told[0].phone == nil)
        await scene.see(.claudeCode, chat("旅行计划", .running, key: "1", app: .terminal))
        await scene.see(.claudeCode, chat("旅行计划", .ended(.cancelled), key: "1", app: .terminal))
        #expect(scene.told.last?.text.contains("被停止") == true)
        #expect(scene.told.allSatisfy { $0.text.utf16.count <= AgentAlert.longest })
    }

    @MainActor @Test func aChatThatGoesOnByItselfHasNotFinished() async {
        let scene = Scene(), running = chat("Rome", .running), over = chat("Rome", .ended(.finished))
        defer { scene.end() }
        // A message that waited in line, or a job in the background, starts it again.
        for state in [running, over, running, running, over, running] { await scene.look(.orca, [state].map { var chat = $0; chat.app = .orca; return chat }) }
        #expect(scene.told.isEmpty)
        var last = over
        last.app = .orca
        await scene.look(.orca, [last])
        #expect(scene.told.isEmpty)
        await scene.look(.orca, [last])
        #expect(scene.told.count == 1)
        await scene.look(.orca, [last])
        #expect(scene.told.count == 1)
        // A question or a failure doesn't wait.
        await scene.look(.claudeWindow, [running])
        await scene.look(.claudeWindow, [chat("Rome", .ended(.failed))])
        #expect(scene.told.count == 2)
    }

    @MainActor @Test func asksOnScreenAndRoutesLaterAlertsToThePhone() async {
        let scene = Scene(), phone = UUID()
        defer { scene.end() }
        scene.view = OpenView(app: "com.anthropic.claudefordesktop", titles: ["Trip to Rome - Claude"])
        scene.phone = (phone, true)
        await scene.see(.claudeWindow, chat("Trip to Rome", .needsInput(.question)))
        #expect(scene.told.count == 1 && scene.told[0].phone == nil)
        #expect(scene.told.first?.text == "Claude in the desktop app has a question for you about “Trip to Rome”.")
        await scene.see(.claudeWindow, chat("Trip to Rome", .needsInput(.question)))
        scene.isAtMac = false
        scene.readings[.claudeCode] = .chats([chat("Trip to Rome", .needsInput(.input), key: "from-log")])
        await scene.see(.claudeWindow, chat("Trip to Rome", .needsInput(.question)))
        #expect(scene.told.count == 1)   // the other reader saw the same pause
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)))
        #expect(scene.told.count == 2 && scene.told.last?.phone == phone)
    }

    @MainActor @Test func nothingIsToldAboutTheChatInFrontOfTheUser() async {
        let scene = Scene(), claude = "com.anthropic.claudefordesktop"
        defer { scene.end() }
        scene.view = OpenView(app: claude, titles: ["Claude", "Trip to Rome - Claude"])
        await scene.see(.claudeWindow, chat("Trip to Rome", .running), chat("Tax", .running))
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)), chat("Tax", .ended(.finished)))
        #expect(scene.told.count == 1 && scene.told[0].text.contains("Tax"))
        // The user saw the end and went on to another chat, so the list has no mark for it.
        await scene.see(.claudeWindow, chat("Trip to Rome", .running))
        scene.view = OpenView(app: claude, titles: ["Tax - Claude"])
        for _ in 0..<5 { await scene.see(.claudeWindow, chat("Trip to Rome", .quiet)) }
        #expect(scene.told.count == 1)
        // Open in a window behind another app, it isn't in front of anybody.
        scene.view = OpenView(app: "com.apple.Safari", titles: ["Trip to Rome"])
        await scene.see(.claudeWindow, chat("Trip to Rome", .running))
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)))
        #expect(scene.told.count == 2)
        // Neither is anything on a Mac that the user has left.
        scene.view = OpenView(app: claude, titles: ["Trip to Rome - Claude"])
        scene.isAtMac = false
        await scene.see(.claudeWindow, chat("Trip to Rome", .running))
        await scene.see(.claudeWindow, chat("Trip to Rome", .ended(.finished)))
        #expect(scene.told.count == 3)
    }

    @MainActor @Test func oneChatInTwoPlacesIsToldOnce() async {
        let scene = Scene(), gpt = ChatApp.chatGPT
        defer { scene.end() }
        scene.readings[.codex] = .chats([chat("Trip", .running, key: "1", app: gpt)])
        await scene.see(.chatGPTWindow, chat("Trip", .running, key: "w", app: gpt))
        scene.readings[.codex] = .chats([chat("Trip", .ended(.finished), key: "1", app: gpt)])
        await scene.see(.chatGPTWindow, chat("Trip", .ended(.finished), key: "w", app: gpt))
        #expect(scene.told.count == 1)
        // Two chats of one name in the same place are two.
        await scene.see(.claudeWindow, chat("New chat", .running, key: "a"), chat("New chat", .running, key: "b"))
        await scene.see(.claudeWindow, chat("New chat", .ended(.finished), key: "a"), chat("New chat", .ended(.finished), key: "b"))
        #expect(scene.told.count == 3)
        // What Jarvis sent itself has its own alert, also if that came first.
        scene.followed = ["sent"]
        await scene.see(.claudeWindow, chat("Poem", .running, key: "sent"))
        scene.followed = []
        await scene.see(.claudeWindow, chat("Poem", .ended(.finished), key: "sent"))
        #expect(scene.told.count == 3)
    }

    @MainActor @Test func thePhoneIsToldWhenTheUserIsAway() async {
        let scene = Scene(), phone = UUID()
        defer { scene.end() }
        func finish() async -> UUID? {
            await scene.see(.claudeWindow, chat("Rome", .running))
            await scene.see(.claudeWindow, chat("Rome", .ended(.finished)))
            return scene.told.last?.phone
        }
        scene.isAtMac = false
        #expect(await finish() == nil)   // no phone: it waits for the user at the Mac
        scene.phone = (phone, false)
        #expect(await finish() == phone)
        scene.isAtMac = true
        #expect(await finish() == nil)
        scene.touched = ChatScan.untouched + 1
        #expect(await finish() == nil)   // perhaps reading, and the phone is in a pocket
        scene.phone = (phone, true)
        #expect(await finish() == phone)
        #expect(scene.told.count == 5)
    }
}
