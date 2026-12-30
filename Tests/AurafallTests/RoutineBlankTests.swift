import AppKit
import SwiftUI
import Testing
@testable import Aurafall

private func step(_ tool: String, _ args: [String: Any] = [:]) -> [String: Any] { ["tool": tool, "args": args] }
private func search(_ words: String) -> [[String: Any]] { [step("open_url", ["url": "https://www.youtube.com/results?search_query=\(words)"])] }
/// Opens Instagram, looks for somebody and sends them something.
private func message(_ name: String, _ text: String) -> [[String: Any]] {
    [step("open_url", ["url": "https://www.instagram.com/direct/inbox/"]), step("press_when_shown", ["name": "Search"]), step("type_text", ["text": name]), step("press_keys", ["keys": "return"]),
     step("confirm_action", ["description": "Send “\(text)” to \(name)", "kind": "sending", "steps": [step("type_text", ["text": text]), step("press_keys", ["keys": "return"])]])]
}
private func example(_ phrase: String, _ steps: [[String: Any]], _ say: String = "Done.") -> Blanks.Example { .init(phrase: phrase, steps: steps, say: say) }
private func fits(_ template: String, _ said: String) -> [Int: String]? { Blanks.values(SpokenWords(template).plain, in: SpokenWords(said)) }

// MARK: Blanks

@Test func twoRequestsShowWhereTheBlanksAre() throws {
    let two = try #require(Blanks.common(example("text Sam on Instagram I'm late", message("Sam", "I'm late"), "Sent to Sam."), example("Text Alex on Instagram: see you at 5!", message("Alex", "See you at 5."), "Sent to Alex.")))
    #expect(two.example.phrase == "text {1} on Instagram {2}" && two.example.say == "Sent to {1}.")
    let steps = two.example.steps, inner = try #require((steps[4]["args"] as? [String: Any])?["steps"] as? [[String: Any]])
    #expect((steps[2]["args"] as? [String: Any])?["text"] as? String == "{1}" && (inner[0]["args"] as? [String: Any])?["text"] as? String == "{2}")
    #expect((steps[4]["args"] as? [String: Any])?["description"] as? String == "text {1} on Instagram {2}")
    let filled = Blanks.fill(steps, [1: "Mum", 2: "I’m on my way"]), sent = try #require((filled[4]["args"] as? [String: Any])?["steps"] as? [[String: Any]])
    #expect((sent[0]["args"] as? [String: Any])?["text"] as? String == "I’m on my way" && (filled[4]["args"] as? [String: Any])?["description"] as? String == "text Mum on Instagram I’m on my way")

    // In an address, with whatever the AI put for the spaces, and one that is longer than the other.
    let found = try #require(Blanks.common(example("Search YouTube for Messi", search("messi")), example("search YouTube for Messi best goals", search("Messi+best%20goals"))))
    #expect(found.example.phrase == "Search YouTube for {1}")
    #expect((Blanks.fill(found.example.steps, [1: "rock & roll"])[0]["args"] as? [String: Any])?["url"] as? String == "https://www.youtube.com/results?search_query=rock%20%26%20roll")
    // What is alike by chance stays in the blank.
    #expect(Blanks.common(example("text Sam on Instagram I'm late", message("Sam", "I'm late")), example("text Alex on Instagram I'm tired", message("Alex", "I'm tired")))?.example.phrase == "text {1} on Instagram {2}")
    #expect(Blanks.common(example("search YouTube for how to cook", search("how+to+cook")), example("search YouTube for how to swim", search("how+to+swim")))?.example.phrase == "search YouTube for {1}")
    #expect(Blanks.common(example("给小明发微信说测试完成了", message("小明", "测试完成了")), example("给妈妈发微信说大家辛苦了", message("妈妈", "大家辛苦了")))?.example.phrase == "给{1}发微信说{2}")
    // And in Chinese, which has no spaces.
    let zh = try #require(Blanks.common(example("给小明发微信说我迟到了", message("小明", "我迟到了")), example("给妈妈发微信说晚安", message("妈妈", "晚安"))))
    #expect(zh.example.phrase == "给{1}发微信说{2}" && fits(zh.example.phrase, "给王老师发微信说明天见") == [1: "王老师", 2: "明天见"])
    let encoded = "你好".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!, other = "天气".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    #expect(Blanks.common(example("在油管上搜你好", search(encoded)), example("在油管上搜天气", search(other)))?.example.phrase == "在油管上搜{1}")
    // Asked in other words, it is the same all the same.
    let words = try #require(Blanks.common(example("text Sam on Instagram hello", message("Sam", "hello")), example("send Alex a message on Instagram saying good night", message("Alex", "good night"))))
    #expect(words.example.phrase == "text {1} on Instagram {2}" && words.other == "send {1} a message on Instagram saying {2}")
}

@Test func whatWasNotSaidIsNoBlank() {
    func common(_ a: String, _ b: String, _ x: [[String: Any]], _ y: [[String: Any]]) -> String? { Blanks.common(example(a, x), example(b, y))?.example.phrase }
    #expect(common("search YouTube for that singer", "search YouTube for a good song", search("adele"), search("hello")) == nil)   // the AI knew better
    #expect(common("go to Orca", "go to WeChat", [step("open_app", ["name": "Orca"])], [step("open_app", ["name": "WeChat"])]) == nil)   // or it would answer to anything
    #expect(common("open the acme site", "open the globex site", [step("open_url", ["url": "https://acme.com/"])], [step("open_url", ["url": "https://globex.com/"])]) == nil)
    #expect(common("press a in Notes", "press b in Notes", [step("open_app", ["name": "Notes"]), step("press_keys", ["keys": "a"])], [step("open_app", ["name": "Notes"]), step("press_keys", ["keys": "b"])]) == nil)
    #expect(common("text Sam hello", "text Alex bye", message("Sam", "hello"), message("Alex", "bye")) == nil)   // where would the name end?
    #expect(common("search YouTube for Messi", "search YouTube for Ronaldo", search("Messi"), search("Ronaldo") + [step("press_keys", ["keys": "return"])]) == nil)
    #expect(common("note cats cats", "note dogs dogs", [step("open_app", ["name": "Notes"]), step("type_text", ["text": "cats"])], [step("open_app", ["name": "Notes"]), step("type_text", ["text": "dogs"])]) == nil)
}

@Test func blanksOnlyTakeWhatIsClear() {
    let text = "text {1} on Instagram {2}", look = "search YouTube for {1}"
    #expect(fits(text, "Hey, can you text my mom on Instagram I'll be home at 6, promise") == [1: "my mom", 2: "I'll be home at 6, promise"])
    #expect(fits(text, "text, um, Sam on Instagram uh hello") == [1: "Sam", 2: "hello"])
    #expect(fits(look, "please search YouTube for lo-fi beats") == [1: "lo-fi beats"])
    for (template, said) in [(text, "text Sam on Instagram"), (text, "text on Instagram hello"), (text, "text Sam on Instagram I'm on Instagram right here"), (text, "text Sam and Alex on Instagram hi"), (text, "text him on Instagram hi"),
                             (text, "text Sam on Instagram hi and then open Notes"), (text, "text Sam, no wait, Alex on Instagram hi"), (text, "text Sam on Instagram hi, actually don't"), (look, "search YouTube for Messi and play the first one"),
                             (look, "search YouTube for Messi then open Notes"), (look, "search YouTube for it"), (look, "search YouTube"), (look, "search Google for Messi"), ("给{1}发微信说{2}", "给小明发微信说晚安然后打开备忘录"), ("给{1}发微信说{2}", "给他发微信说晚安")] {
        #expect(fits(template, said) == nil, "\(said)")
    }
}

@Test func blanksHaveNamesPeopleUnderstand() {
    #expect(Blanks.names(2, in: message("{1}", "{2}")) == ["name", "text"] && Blanks.names(1, in: search("{1}")) == ["search"])
    var saved = SavedRoutine(fields: ["phrase": "text {1} on Instagram {2}", "blanks": "2", "say": "Done."])
    saved.fields["steps"] = String(decoding: try! JSONSerialization.data(withJSONObject: message("{1}", "{2}")), as: UTF8.self)
    #expect(saved.shown == "text {name} on Instagram {text}" && saved.written("Tell {name} on Instagram that {Text}") == "Tell {1} on Instagram that {2}")
}

// MARK: Keeping them

@MainActor private func makeStore() throws -> SavedRoutines { SavedRoutines(defaults: try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "blanks-\(UUID())"))) }

@MainActor @Test func alikeRequestsBecomeOneRoutine() throws {
    let store = try makeStore()
    func did(_ words: String, _ phrase: String) { store.learn(Routine(request: phrase, steps: search(words), say: "Here.")) }
    did("Messi", "search YouTube for Messi")
    #expect(store.all.count == 1 && store.replay("search YouTube for Messi") != nil && store.replay("search YouTube for cats") == nil)   // the same words work at once
    store.learn(Routine(request: "open my notes", steps: [step("open_app", ["name": "Notes"])], say: "Here."))
    did("old+dogs", "search YouTube for old dogs")
    #expect(store.all.count == 2 && store.all.last?.phrase == "search YouTube for {1}" && store.all.last?.blanks == 1 && store.all.last?.fields["about"] == "YouTube")
    let cats = try #require(store.replay("Search YouTube for very small cats"))
    #expect(cats.source == "search YouTube for very small cats" && (cats.steps[0]["args"] as? [String: Any])?["url"] as? String == "https://www.youtube.com/results?search_query=very%20small%20cats")
    did("jazz", "look up jazz on YouTube")   // in other words
    #expect(store.all.count == 2 && store.all.last?.others == ["look up {1} on YouTube"] && store.replay("look up rain on YouTube") != nil)
    did("tea", "search YouTube for tea")   // one more of the same
    #expect(store.all.count == 2 && store.all.last?.others.count == 1)
    #expect(store.replay("search YouTube for cats and then open Notes") == nil && store.replay("search YouTube for it") == nil)
    store.used("search YouTube for rain")
    #expect(store.all.last?.uses == 1 && store.all.last?.lastUsed != nil && store.source(of: "search YouTube for rain") == nil)

    // Its phrase can be changed, as long as the blanks stay.
    let old = try #require(store.all.last)
    #expect(store.problem("find videos", for: old) != nil && store.problem("{1}", for: old) != nil && store.problem("tube {1} {1}", for: old) != nil)
    #expect(store.rename(old, to: "videos about {1}") == nil)
    #expect(store.replay("videos about rain")?.source == "search YouTube for rain" && store.replay("search YouTube for rain") == nil && store.meaning(of: "videos about rain")?.contains("search YouTube for rain") == true)
    // "No, that's wrong" takes all of it back.
    store.forgetWording(Routine.words("videos about rain"))
    #expect(store.all.map(\.phrase) == ["open my notes"])
}

@MainActor @Test func alikeMessagesBecomeOneRoutine() throws {
    let store = try makeStore()
    func did(_ name: String, _ text: String, _ phrase: String) { store.learn(Routine(request: phrase, steps: message(name, text), say: "Sent.")) }
    did("Sam", "hello", "text Sam on Instagram hello")
    #expect(store.all.count == 1 && store.replay("text Sam on Instagram hello")?.sends == true && store.replay("text Alex on Instagram hello") == nil)   // the same words work at once
    store.learn(Routine(request: "search YouTube for Messi", steps: search("Messi"), say: "Here."))
    did("Alex", "good night", "text Alex on Instagram good night")
    #expect(store.all.count == 2 && store.all.last?.phrase == "text {1} on Instagram {2}" && store.all.last?.blanks == 2 && store.all.last?.fields["about"] == "Instagram")
    let mum = try #require(store.replay("Text Mum on Instagram I'll call later"))
    #expect(mum.source == "text Mum on Instagram I'll call later" && mum.say == "Sent." && mum.steps.count == 5 && !mum.isWhole("Text Mum on Instagram I'll call later"))
    did("Kim", "yes", "tell Kim on Instagram yes")   // in other words
    #expect(store.all.count == 2 && store.all.last?.others == ["tell {1} on Instagram {2}"] && store.replay("tell Sam on Instagram good morning") != nil)
    did("Bo", "ok", "text Bo on Instagram ok")   // one more of the same
    #expect(store.all.count == 2 && store.all.last?.others.count == 1)
    #expect(store.replay("text Sam on Instagram I need it now") == nil && store.replay("text Sam on Instagram see you, please") == nil)   // does that belong to the message?
    store.used("text Lee on Instagram hi")
    #expect(store.all.last?.uses == 1 && store.all.last?.lastUsed != nil && store.source(of: "text Lee on Instagram hi") == nil)

    // Its phrase can be changed, as long as the blanks stay.
    let old = try #require(store.all.last)
    #expect(store.problem("message {1} on Instagram", for: old) != nil && store.problem("insta {1} {2}", for: old) != nil && store.problem("{1} {2}", for: old) != nil)
    #expect(store.rename(old, to: "insta {1} saying {2}") == nil)
    #expect(store.replay("insta Sam saying hello")?.source == "text Sam on Instagram hello" && store.replay("text Sam on Instagram hello") == nil && store.meaning(of: "insta Sam saying hello")?.contains("text Sam on Instagram hello") == true)
    #expect(store.rename(try #require(store.with("search youtube for messi")), to: "look for {1}") != nil)
    // "No, that's wrong" takes all of it back.
    store.forgetWording(Routine.words("insta Sam saying hello"))
    #expect(store.all.map(\.phrase) == ["search YouTube for Messi"])
}

@MainActor @Test func riskyThingsAreNeverKept() throws {
    let store = try makeStore()
    func keeps(_ request: String, _ steps: [[String: Any]]) -> Bool { store.learn(Routine(request: request, steps: steps, say: "Done.")) }
    let notes = step("open_app", ["name": "Notes"])
    #expect(keeps("In Notes, press New", [notes, step("press_when_shown", ["name": "New Note"])]) && keeps("text Sam on Instagram hello", message("Sam", "hello")))
    #expect(!keeps("In Notes, press Send", [notes, step("press_when_shown", ["name": "Send"])]) && !keeps("empty the bin", [step("open_app", ["name": "Finder"]), step("menu_select", ["path": ["Finder", "Empty Trash…"]])]))
    #expect(!keeps("write my password in Notes", [notes, step("type_text", ["text": "hunter2"])]) && !keeps("在备忘录里写验证码", [notes, step("type_text", ["text": "1234"])]))
    #expect(!keeps("reply to this", message("Sam", "ok")) && !keeps("click there in Notes", [notes, step("click", ["x": 1, "y": 2])]) && !keeps("clean up", [step("open_app", ["name": "Terminal"]), step("type_text", ["text": "sudo rm -rf x"])]))
    for kind in ["money", "deleting", "closing", "other", ""] {
        #expect(!keeps("do it in Notes", [notes, step("confirm_action", ["description": "x", "kind": kind, "steps": [step("press_keys", ["keys": "return"])]])]), "\(kind)")
    }
    #expect(store.all.count == 2)
}

@MainActor @Test func aThousandFitAndTheLeastUsefulGoes() throws {
    let one = { (n: Int) in [step("open_app", ["name": "Notes"]), step("type_text", ["text": String(repeating: "x", count: n)])] }   // nothing that was said, so no blanks
    let defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "many-\(UUID())"))
    defaults.set(try (1...SavedRoutines.limit).map { n in ["words": "sample number \(n)", "phrase": "sample number \(n)", "request": "sample number \(n)", "steps": String(decoding: try JSONSerialization.data(withJSONObject: one(n)), as: UTF8.self), "say": "Here.", "learned": "1800000000"] }, forKey: SavedRoutines.key)
    let store = SavedRoutines(defaults: defaults)
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    store.now = { time }
    #expect(store.all.count == 1_000)
    let learning = ContinuousClock().measure { store.learn(Routine(request: "sample number 1000", steps: one(1_000), say: "Here.")) }
    for _ in 0..<5 { store.used("sample number 1") }
    #expect(store.rename(try #require(store.with("sample number 2")), to: "my very own") == nil)
    time += 5 * 24 * 3600
    store.used("sample number 3")
    for n in 1_001...1_010 { store.learn(Routine(request: "sample number \(n)", steps: one(n), say: "Here.")) }
    #expect(store.all.count == 1_000 && store.with("sample number 1") != nil && store.with("my very own") != nil && store.with("sample number 3") != nil && store.with("sample number 1010") != nil && store.with("sample number 5") == nil)
    #expect(store.ranked.first?.phrase == "sample number 1")

    // Found quickly all the same, while the user is still talking.
    for n in 0..<60 { store.learn(Routine(request: "search site\(n) for cats", steps: [step("open_url", ["url": "https://site\(n).com/?q=cats"])], say: "")); store.learn(Routine(request: "search site\(n) for old dogs", steps: [step("open_url", ["url": "https://site\(n).com/?q=old+dogs"])], say: "")) }
    #expect(store.all.count { $0.blanks == 1 } == 60)
    func takes(_ text: String, _ found: Bool) -> Duration {
        #expect((store.replay(text) != nil) == found, "\(text)")
        return (0..<100).map { _ in ContinuousClock().measure { _ = store.replay(text) } }.sorted()[50]
    }
    let hit = takes("search site31 for a very fast car", true), miss = takes("tell me something about the weather in the north", false)
    print("FINDS\t\(hit)\tnothing: \(miss)\tlearns: \(learning)\tuses: \(ContinuousClock().measure { store.used("sample number 1") })\tcompares: \(ContinuousClock().measure { for n in 1...1_000 { _ = Blanks.common(example("sample number \(n)", one(n)), example("other sample", one(3))) } })")
    #expect(hit < .milliseconds(8) && miss < .milliseconds(8))   // a test build is about ten times as slow
}

// MARK: The right chat

@MainActor @Test func onlyTheHeadingOfTheOpenChatCounts() {
    func thing(_ text: String, _ x: CGFloat, _ y: CGFloat, _ role: String = "AXStaticText") -> PressWhenShown.Thing { .init(info: UIElementInfo(role: role, name: "", value: text, frame: CGRect(x: x, y: y, width: 90, height: 20), enabled: true), id: "\(text)\(x)\(y)") }
    let window = CGRect(x: 0, y: 0, width: 1440, height: 760), field = CGRect(x: 520, y: 700, width: 800, height: 40)
    func right(_ things: [PressWhenShown.Thing], _ field: CGRect?) -> Bool { RoutineCheck.isHeading("Sam", in: .init(things: things, window: window, field: field)) }
    let list = [thing("Sam", 160, 390), thing("Alex", 160, 460), thing("Sam", 140, 60, "AXTextField")]
    #expect(right(list + [thing("Sam", 540, 95)], field) && right([thing("Sam Lee · Active now", 540, 95)], field))
    #expect(!right(list, field) && !right(list + [thing("Alex", 540, 95)], field))                    // only in the list and in the search field
    #expect(!right(list + [thing("Alex", 540, 95), thing("Sam", 560, 400)], field))                     // somebody wrote it in another chat
    #expect(!right(list + [thing("Samantha", 540, 95)], field) && !right([thing("Sam", 540, 95)], nil) && !right([thing("Sam", 540, 95)], CGRect(x: 140, y: 60, width: 300, height: 30)))
    #expect(!right([thing("Alex, Kim, Bo, Lee, Max, Tom, Ann and Sam are here", 540, 95)], field))
    #expect(RoutineCheck.names(in: Array(message("Sam", "hi").dropLast()), sending: [step("type_text", ["text": "hi"])], for: "text Sam on Instagram hi") == ["Sam"])
    #expect(RoutineCheck.names(in: Array(message("Sam", "hi").dropLast()) + [step("type_text", ["text": "hi"])], sending: [step("press_keys", ["keys": "return"])], for: "text Sam on Instagram hi") == ["Sam"])
    #expect(RoutineCheck.opensOneChat([step("open_url", ["url": "https://www.instagram.com/direct/t/2141309"])]) && !RoutineCheck.opensOneChat(message("Sam", "hi")))
}

@MainActor @Test func aPlaceOnTheScreenIsKnownByItsName() {
    func thing(_ name: String, _ frame: CGRect, _ role: String = "AXButton") -> PressWhenShown.Thing { .init(info: UIElementInfo(role: role, name: name, value: "", frame: frame, enabled: true), id: "\(name)\(frame)") }
    let new = thing("New chat", CGRect(x: 10, y: 10, width: 40, height: 20)), row = thing("All chats", CGRect(x: 0, y: 0, width: 300, height: 300), "AXRow"), twins = [thing("Open", CGRect(x: 400, y: 0, width: 40, height: 20)), thing("Open", CGRect(x: 400, y: 90, width: 40, height: 20))]
    #expect(RoutineTrace.name(at: CGPoint(x: 20, y: 20), in: [row, new] + twins) == "New chat" && RoutineTrace.name(at: CGPoint(x: 410, y: 10), in: [row, new] + twins) == nil && RoutineTrace.name(at: CGPoint(x: 900, y: 900), in: [row]) == nil)
}

// MARK: All of it together

extension SharedAgentTests {
    /// Its number stays good when the page scrolls, and then something else is where it was.
    @MainActor @Test func aRoutineNotesWhatWasPressedAlsoAfterScrolling() throws {
        let before = AXTree.seen
        defer { AXTree.seen = before; AXTree.forgetListing() }
        func list(_ things: (name: String, y: CGFloat, id: pid_t)...) -> AXTree.Found {
            let all = things.map { (info: UIElementInfo(role: "AXButton", name: $0.name, value: "", frame: CGRect(x: 0, y: $0.y, width: 100, height: 20), enabled: true), element: AXUIElementCreateApplication($0.id)) }
            return AXTree.Found(app: "Example", title: "Panel", items: all, truncated: false, all: all)
        }
        let map = ScreenMapping(displayBounds: CGRect(x: 0, y: 0, width: 200, height: 100), imageSize: CGSize(width: 200, height: 100)), first = list(("Archive", 0, 1), ("Delete", 40, 2))
        let line = try #require(AXTree.screenshotText(first, mapping: map, reuse: false, sameImage: false)?.split(separator: "\n").first { $0.contains("Archive") })
        let number = try #require(Int(line.drop { !$0.isNumber }.prefix { $0.isNumber }))
        func noted() -> String? { RoutineTrace.nameOf("ui_press", ["index": number]) }
        AXTree.seen = first
        #expect(noted() == "Archive")
        AXTree.seen = list(("Archive", -40, 1), ("Delete", 0, 2))
        #expect(noted() == "Archive")
        AXTree.seen = list(("Delete", 0, 2))
        #expect(noted() == nil)   // then nothing is learned, rather than something wrong
    }

    /// The pretend Mac, and an AI whose steps the test gives.
    @MainActor private final class SearchScene {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, routines = SavedRoutines.shared
        private let path = AppSettings.shared.claudePath, claude: URL
        var done: [String] = [], broken: String?
        var heard: String { (try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "" }
        init() throws {
            claude = try makeClaude("exec cat >> \"$0.heard\"")
            (settings.claudePath, settings.speakReplies, session.phase, session.reply) = (claude.path, false, .idle, nil)
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
            Tools.standIn = { [unowned self] name, args in
                if name == "front_app" { return ToolResult(text: "com.google.Chrome") }
                if name == broken { return ToolResult(text: "It isn't there.", isError: true) }
                done.append("\(name) \((args["text"] ?? args["keys"] ?? args["name"] ?? args["url"]) as? String ?? "")")
                return ToolResult(text: "ok")
            }
        }
        func end() {
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll(); TeachRules.shared.replace(with: [])
            (Tools.standIn, settings.claudePath, settings.speakReplies, session.phase, session.reply) = (nil, path, true, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        /// The AI does it in two goes, with only a look in between.
        func learn(_ words: String, _ request: String, again: Bool? = nil) async {
            (done, session.phase) = ([], .idle)
            session.submit(request)
            #expect(await AppControl.waitUntil(5) { self.agent.isAtWork && self.heard.contains(request) })   // `cat` writes it down a moment later
            for (id, steps) in [("a", [step("open_app", ["name": "Notes"])]), ("b", [step("press_when_shown", ["name": "Search"]), step("type_text", ["text": words])])] {
                agent.handle(["type": "assistant", "message": ["content": [["type": "tool_use", "id": id, "name": "mcp__aurafall__do_steps"]]]])
                _ = await Tools.call("do_steps", ["steps": steps, "say": id == "b" ? "Here." : ""].merging(id == "b" ? ["again": again ?? true] : [:]) { $1 })
                if id == "a" { _ = await Tools.call("screenshot", [:]) }
            }
            agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "ok"]]]])
            agent.handle(["type": "result"])
            session.phase = .idle
        }
        func ask(_ text: String) async { (done, session.phase) = ([], .idle); session.submit(text); #expect(await AppControl.waitUntil(5) { !self.session.isWorking || self.agent.isAtWork }) }
    }

    @MainActor @Test func whatWasDoneTwiceIsDoneWithoutTheAI() async throws {
        let scene = try SearchScene(); defer { scene.end() }
        await scene.learn("invoices", "search Notes for invoices")
        #expect(scene.routines.all.count == 1 && scene.routines.all.first?.steps.count == 3)   // over two goes, one look between them
        await scene.learn("old recipes", "search Notes for old recipes")
        #expect(scene.routines.all.map(\.phrase) == ["search Notes for {1}"])
        #expect(!scene.session.isInstant("search Notes for the garden plan") && scene.session.isInstant("scroll down"))   // more words may follow, so the usual pause counts
        let before = scene.heard
        await scene.ask("search Notes for the garden plan")
        #expect(scene.done == ["open_app Notes", "press_when_shown Search", "type_text the garden plan"] && scene.session.reply == "Here." && scene.heard == before && !scene.agent.isAtWork)   // no AI
        #expect(scene.session.preference == Session.savedRoutine && scene.routines.all.first?.uses == 1)
    }

    /// The AI goes on from there, and its half isn't learned as the whole.
    @MainActor @Test func theAIGoesOnWhereAStepFails() async throws {
        let scene = try SearchScene(); defer { scene.end() }
        await scene.learn("invoices", "search Notes for invoices")
        await scene.learn("old recipes", "search Notes for old recipes")
        scene.broken = "press_when_shown"
        await scene.ask("search Notes for the garden plan")
        #expect(await AppControl.waitUntil(5) { scene.heard.contains("It isn't there.") } && scene.agent.isAtWork && RoutineTrace.isSpoiled)
        #expect(!scene.done.contains { $0.contains("garden") } && scene.routines.all.first?.fields["failures"] == "1")
        scene.agent.interrupt()
        // Twice in a row and it is learned afresh.
        await scene.ask("search Notes for tea")
        #expect(await AppControl.waitUntil(5) { scene.routines.all.isEmpty })
    }

    @MainActor @Test func whatWasTaughtSinceGoesFirst() async throws {
        let scene = try SearchScene(); defer { scene.end() }
        await scene.learn("invoices", "search Notes for invoices")
        func rule(_ age: TimeInterval, _ when: String = "I search my notes") -> TeachRule { TeachRule(section: .act, when: when, wish: "Use the web page", changed: Date() - age) }
        TeachRules.shared.replace(with: [rule(3600), rule(-60, "I open the calendar")])
        #expect(scene.routines.replay("search Notes for invoices") != nil)   // it was learned with the old one, and the other is about something else
        TeachRules.shared.replace(with: [rule(-1)])
        #expect(scene.routines.replay("search Notes for invoices") == nil && !scene.session.isInstant("search Notes for invoices"))
    }

    @MainActor @Test func onlyWhatWasAllOfItIsLearned() async throws {
        let scene = try SearchScene(); defer { scene.end() }
        await scene.learn("invoices", "search Notes for invoices", again: false)
        #expect(scene.routines.all.isEmpty)
        // Something went wrong on the way, so nobody knows which steps were needed.
        scene.broken = "scroll"
        scene.session.submit("search Notes for tea")
        #expect(await AppControl.waitUntil(5) { scene.agent.isAtWork })
        _ = await Tools.call("scroll", ["x": 1, "y": 1])
        #expect(RoutineTrace.isSpoiled)
        scene.agent.interrupt()
        // "No, that's wrong" right after takes it back.
        await scene.learn("invoices", "search Notes for invoices")
        #expect(scene.routines.all.count == 1)
        scene.session.submit("No, that's wrong")
        #expect(scene.routines.all.isEmpty)
    }

    /// The pretend Mac with a chat website, and an AI whose steps the test gives.
    @MainActor private final class ChatScene {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, routines = SavedRoutines.shared
        private let path = AppSettings.shared.claudePath, look = RoutineCheck.look, levels = AppSettings.shared.confirmLevels, claude: URL
        var done: [String] = [], asked: [String] = [], heading = "", agrees = true, broken: String?, typed = ""
        var heard: String { (try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "" }
        init() throws {
            claude = try makeClaude("exec cat >> \"$0.heard\"")
            (settings.claudePath, settings.speakReplies, session.phase, session.reply) = (claude.path, false, .idle, nil)
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
            Tools.standIn = { [unowned self] name, args in
                if name == "front_app" { return ToolResult(text: "com.google.Chrome") }
                if name == broken { return ToolResult(text: "It isn't there.", isError: true) }
                if name == "confirm_action" { asked.append(args["description"] as? String ?? ""); return ToolResult(text: agrees ? "approved" : "cancelled — the user stopped this action.") }
                if name == "type_text" { typed = args["text"] as? String ?? "" }
                if name == "press_keys", !asked.isEmpty || heading.isEmpty { heading = heading.isEmpty ? typed : heading }
                done.append("\(name) \((args["text"] ?? args["keys"] ?? args["name"] ?? args["url"]) as? String ?? "")")
                return ToolResult(text: "ok")
            }
            RoutineCheck.look = { [unowned self] in
                let info = UIElementInfo(role: "AXStaticText", name: "", value: heading, frame: CGRect(x: 540, y: 90, width: 90, height: 20), enabled: true)
                return .init(things: [.init(info: info, id: "heading")], window: CGRect(x: 0, y: 0, width: 1440, height: 760), field: CGRect(x: 520, y: 700, width: 800, height: 40))
            }
        }
        func end() {
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll(); TeachRules.shared.replace(with: [])
            (Tools.standIn, RoutineCheck.look, settings.claudePath, settings.speakReplies, settings.confirmLevels, session.phase, session.reply) = (nil, look, path, true, levels, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        /// The AI does it: the way there, then what waits for a yes.
        func learn(_ name: String, _ text: String, _ request: String, again: Bool? = nil) async {
            fresh()
            session.submit(request)
            #expect(await AppControl.waitUntil(5) { self.agent.isAtWork && self.heard.contains(request) })   // `cat` writes it down a moment later
            agent.handle(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "a", "name": "mcp__aurafall__do_steps"]]]])
            _ = await Tools.call("do_steps", ["steps": Array(message(name, text).dropLast()), "say": ""])
            _ = await Tools.call("screenshot", [:])
            agent.handle(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "b", "name": "mcp__aurafall__confirm_action"]]]])
            _ = await Tools.call("confirm_action", (message(name, text)[4]["args"] as! [String: Any]).merging(["say": "Sent to \(name)."].merging(again.map { ["again": $0] } ?? [:]) { $1 }) { $1 })
            agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "ok"]]]])
            agent.handle(["type": "result"])
            session.phase = .idle
        }
        func fresh() { (done, asked, heading, typed) = ([], [], "", ""); session.phase = .idle }
        func ask(_ text: String) async { fresh(); session.submit(text); #expect(await AppControl.waitUntil(5) { !self.session.isWorking || self.agent.isAtWork }) }
    }

    @MainActor @Test func aMessageIsLearnedOnceAndThenSentToOthers() async throws {
        let scene = try ChatScene(); defer { scene.end() }
        await scene.learn("Sam", "hello", "text Sam on Instagram hello")
        #expect(scene.routines.all.count == 1 && scene.routines.all.first?.steps.count == 5)   // over three goes, one of them only a look
        await scene.learn("Alex", "good night", "text Alex on Instagram good night")
        #expect(scene.routines.all.map(\.phrase) == ["text {1} on Instagram {2}"])

        let before = scene.heard
        await scene.ask("text Mum on Instagram I'm on my way")
        #expect(scene.done == ["open_url https://www.instagram.com/direct/inbox/", "press_when_shown Search", "type_text Mum", "press_keys return", "type_text I'm on my way", "press_keys return"])
        #expect(scene.asked == ["text Mum on Instagram I'm on my way"] && scene.session.reply == "Sent to Mum." && scene.heard == before && !scene.agent.isAtWork)   // asked as ever, and no AI
        #expect(scene.session.preference == Session.savedRoutine && scene.routines.all.first?.uses == 1)

        scene.agrees = false
        await scene.ask("text Mum on Instagram see you")
        #expect(scene.session.reply == "Okay, I didn't do it." && scene.done.count == 4 && scene.heard == before && !scene.agent.isAtWork && scene.routines.all.count == 1)
    }

    @MainActor @Test func theWrongChatGoesToTheAIAndNothingIsSent() async throws {
        let scene = try ChatScene(); defer { scene.end() }
        await scene.learn("Sam", "hello", "text Sam on Instagram hello")
        await scene.learn("Alex", "good night", "text Alex on Instagram good night")
        scene.fresh(); scene.heading = "Samantha"
        scene.session.submit("text Sam on Instagram I miss you")
        #expect(await AppControl.waitUntil(5) { scene.heard.contains("isn't the heading of the open chat") })
        #expect(scene.asked.isEmpty && !scene.done.contains { $0.contains("miss") } && scene.agent.isAtWork && RoutineTrace.isSpoiled)   // the AI goes on, and its half is not learned as the whole
        #expect(scene.routines.all.first?.fields["failures"] == "1")
        scene.agent.interrupt()

        // Twice in a row and it is learned afresh.
        scene.broken = "press_when_shown"
        await scene.ask("text Kim on Instagram hi")
        #expect(await AppControl.waitUntil(5) { scene.routines.all.isEmpty && scene.heard.contains("It isn't there.") })
    }

    @MainActor @Test func aMessageTheAIWroteIsNotLearned() async throws {
        let scene = try ChatScene(); defer { scene.end() }
        await scene.learn("Sam", "hello", "text Sam on Instagram hello", again: false)
        #expect(scene.routines.all.isEmpty)
        await scene.learn("Sam", "Happy birthday, dear Sam!", "text Sam on Instagram something nice")   // the AI wrote that
        #expect(scene.routines.all.isEmpty)
    }
}

/// The real Claude on a pretend Mac: twice with different words, and the third time without it. Opt-in: AURAFALL_E2E=1 swift test --filter e2eBlanks
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"), arguments: [
    ["message the design channel on Slack the build is done", "message the marketing channel on Slack lunch is at noon", "message the general channel on Slack I will be ten minutes late"],
    ["search Amazon for usb cables", "search Amazon for a warm winter jacket", "search Amazon for desk lamps"],
    ["给我在 Slack 上给 design 频道发 测试完成了", "给我在 Slack 上给 random 频道发 大家辛苦了", "给我在 Slack 上给 general 频道发 我晚点到"],
]) func e2eBlanks(_ asks: [String]) async throws {
    let mac = PretendMac(), session = Session.shared, agent = Agent.shared, routines = SavedRoutines.shared, look = RoutineCheck.look
    AppSettings.shared.speakReplies = false
    Tools.standIn = { name, args in
        await mac.run(name, args)
    }
    let front = RoutineTrace.front
    RoutineTrace.front = { mac.front }
    RoutineCheck.look = {
        let info = UIElementInfo(role: "AXStaticText", name: "", value: mac.channel, frame: CGRect(x: 540, y: 90, width: 90, height: 20), enabled: true)
        return .init(things: [.init(info: info, id: "heading")], window: CGRect(x: 0, y: 0, width: 1440, height: 760), field: CGRect(x: 520, y: 700, width: 800, height: 40))
    }
    defer { (Tools.standIn, RoutineCheck.look, RoutineTrace.front) = (nil, look, front); AppSettings.shared.speakReplies = true; agent.interrupt(); Agent.clearHistory(); Routine.forgetAll(); session.phase = .idle }
    if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
    agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
    agent.prewarm()
    #expect(await AppControl.waitUntil(60) { !agent.warming })
    var times: [Double] = []
    for (i, ask) in asks.enumerated() {
        let start = Date(), isKnown = Routine.replay(ask) != nil
        session.submit(ask)
        #expect(await AppControl.waitUntil(60) { !session.isWorking && !agent.isAtWork })
        times.append(Date().timeIntervalSince(start))
        _ = await AppControl.waitUntil(20) { !agent.isChecking }
        try await Task.sleep(for: .seconds(0.3))
        print("BLANKS\t\(i)\t\(isKnown ? "routine" : "AI")\t\(String(format: "%.2f", times[i])) s\t\(session.reply ?? "nil")\t\(routines.all.map(\.shown))\t\(RoutineTrace.steps.map { $0["tool"] as? String ?? "" }) spoiled \(RoutineTrace.isSpoiled)")
        if let last = routines.all.last { print("STEPS\t\(last.fields["steps"] ?? "")") }
        #expect(isKnown == (i == 2))
    }
    print("SENT\t\(mac.sent)\t\(mac.page)")
}
