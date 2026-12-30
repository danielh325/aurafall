import AppKit
import SwiftUI
import Testing
@testable import Aurafall

private func step(_ tool: String, _ args: [String: Any] = [:]) -> [String: Any] { ["tool": tool, "args": args] }
private var opensNotes: [[String: Any]] { [step("open_app", ["name": "Notes"])] }
private var opensPlan: [[String: Any]] { [step("open_app", ["name": "Calendar"])] }   // others, or it would be the same routine in other words
private func sample(_ n: Int) -> [[String: Any]] { opensNotes + [step("type_text", ["text": String(repeating: "x", count: n)])] }   // nothing that was said, or they would become one with a blank

/// A store of its own, and the settings behind it.
@MainActor private func makeStore(_ entries: [[String: String]] = []) throws -> (SavedRoutines, UserDefaults) {
    let defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "routines-\(UUID())"))
    if !entries.isEmpty { defaults.set(entries, forKey: SavedRoutines.key) }
    return (SavedRoutines(defaults: defaults), defaults)
}
@MainActor private func stored(_ defaults: UserDefaults) -> [[String: String]] { defaults.array(forKey: SavedRoutines.key) as? [[String: String]] ?? [] }

@MainActor @Test func olderRoutinesLoadAsTheyAre() throws {
    let old = [["words": "open my notes", "steps": #"[{"tool":"open_app","args":{"name":"Notes"}}]"#, "say": "Here."],
               ["words": "tile it left", "steps": #"[{"tool":"window_action","args":{"action":"tile_left"}}]"#, "say": "Done.", "front": "com.apple.Safari"]]
    let (store, defaults) = try makeStore(old)
    #expect(store.all.map(\.fields) == old && stored(defaults) == old)   // looking changes nothing
    #expect(store.all[0].phrase == "open my notes" && store.all[0].request == "open my notes" && store.all[1].front == "com.apple.Safari")
    let routine = try #require(store.replay("Please open my notes!"))
    #expect(routine.steps.count == 1 && routine.say == "Here.")
    #expect(store.replay("tile it left") == nil)   // Safari isn't in front here
    store.used("Open my notes.")
    #expect(store.all.map(\.words) == ["tile it left", "open my notes"] && store.all[1].request == "Open my notes." && store.all[1].fields["steps"] == old[0]["steps"])
    #expect(SavedRoutines(defaults: defaults).all == store.all)
}

/// How room is made once there are a thousand is in `aThousandFitAndTheLeastUsefulGoes`.
@MainActor @Test func eachRequestHasOnePlace() throws {
    let (store, defaults) = try makeStore()
    for n in 1...40 { store.learn(Routine(request: "Show sample \(n)", steps: sample(n), say: "Here.")) }
    store.used("show sample 1")
    store.learn(Routine(request: "show sample 5", steps: sample(5), say: "Again."))   // takes no further place
    #expect(store.all.count == 40 && store.all.last?.phrase == "Show sample 5" && store.all.last?.fields["say"] == "Again.")
    store.learn(Routine(request: "delete it", steps: [step("type_text", ["text": "rm -rf"])], say: "No."))   // not eligible, so nothing goes
    #expect(store.all.count == 40 && store.with("show sample 2") != nil)
    _ = store.replay("show sample 2")   // only looked up, not done
    #expect(store.rename(try #require(store.with("show sample 2")), to: "Sample two") == nil)
    store.learn(Routine(request: "Show sample 41", steps: sample(41), say: "Here."))
    #expect(store.all.count == 41 && Set(store.all.map(\.words)).count == 41 && stored(defaults).count == 41)
    #expect(store.with("sample two") != nil && store.with("show sample 1") != nil && store.with("show sample 41") != nil)
}

@MainActor @Test func aPhraseCanBeChanged() throws {
    let (store, defaults) = try makeStore()
    store.learn(Routine(request: "Open my notes", steps: opensNotes, say: "Here."))
    store.learn(Routine(request: "Show the plan", steps: opensPlan, say: "Here."))
    let notes = store.all[0]
    #expect(store.rename(notes, to: "  ,, please ") != nil && store.rename(notes, to: "show the PLAN!") != nil && store.rename(notes, to: "open that again") != nil)
    #expect(store.all[0] == notes)
    #expect(store.rename(notes, to: "Open MY notes!") == nil)   // only how it looks
    #expect(store.all[0].words == "open my notes" && store.all[0].phrase == "Open MY notes!" && store.meaning(of: "open my notes") == nil)
    #expect(store.rename(notes, to: "Morning setup") == SavedRoutines.isGone)   // that was the one before
    #expect(store.rename(store.all[0], to: "Morning setup") == nil)
    #expect(store.all.map(\.words) == ["morning setup", "show the plan"] && store.replay("open my notes") == nil)
    #expect(store.replay("morning setup")?.steps.count == 1 && store.all[0].request == "Open my notes" && store.meaning(of: "Morning setup")?.contains("Open my notes") == true)
    #expect(SavedRoutines(defaults: defaults).all == store.all)
    store.forget("morning setup")
    #expect(store.all.map(\.words) == ["show the plan"] && stored(defaults).count == 1)
}

/// "In Notes" was part of the request, so no step opens it. It has to be opened all the same under another phrase.
@MainActor @Test func theAppOfTheRequestStaysWithTheSteps() throws {
    let (store, _) = try makeStore()
    store.learn(Routine(request: "In Notes, write hi", steps: [step("press_keys", ["keys": "cmd+n"]), step("type_text", ["text": "hi"])], say: "Done."))
    #expect(store.rename(store.all[0], to: "Say hello") == nil)
    let routine = try #require(store.replay("say hello"))
    #expect(routine.source == "In Notes, write hi" && routine.summary() == "Opens Notes, presses cmd+n and types “hi”")
}

@MainActor @Test func newStepsReplaceOnlyTheRoutineTheyWereMadeFor() throws {
    let (store, _) = try makeStore()
    store.learn(Routine(request: "Open my notes", steps: opensNotes, say: "Here."))
    store.learn(Routine(request: "Show the plan", steps: opensPlan, say: "Here."))
    let notes = store.all[0], new = Routine(request: "Open Safari for me", steps: [step("open_app", ["name": "Safari"])], say: "New.")
    #expect(store.replace(notes, with: Routine(request: "x", steps: [step("click")], say: ""), front: nil) != nil && store.all[0] == notes)
    #expect(store.replace(notes, with: new, front: nil) == nil)
    #expect(store.all.map(\.words) == ["show the plan", "open my notes"] && store.all[1].phrase == "Open my notes" && store.all[1].request == "Open Safari for me" && store.all[1].fields["say"] == "New.")
    #expect(store.replace(notes, with: new, front: nil) == SavedRoutines.isGone)
    let front = Routine(request: "Put it left", steps: [step("window_action", ["action": "tile_left"])], say: "Done.")
    #expect(store.replace(store.all[0], with: front, front: nil) != nil && store.replace(store.all[0], with: front, front: "com.apple.Safari") == nil && store.all[1].front == "com.apple.Safari")
    #expect(store.replace(store.all[1], with: new, front: "com.apple.Safari") == nil && store.all[1].front == nil)
}

@MainActor @Test func whatElseAnswersToAPhraseIsSaid() {
    for phrase in ["27", "scroll down", "stop", "unlock my Mac", "/live", "go to YouTube"] { #expect(Routine.precedence(over: phrase) != nil, "\(phrase)") }
    #expect(Routine.precedence(over: "new tab")?.contains("browser") == true && Routine.precedence(over: "morning setup") == nil)
}

@MainActor @Test func stepsAreDescribedInWords() {
    func words(_ steps: [[String: Any]], limit: Int? = nil) -> String { Routine(request: "x", steps: steps, say: "").summary(limit: limit) }
    #expect(words(opensNotes) == "Opens Notes")
    #expect(words([step("browser_navigate", ["url": "https://github.com/a/b?token=1", "browser": "chrome"])]) == "Opens github.com in Google Chrome")
    #expect(words([step("open_app", ["name": "Terminal"]), step("type_text", ["text": "npm run dev"]), step("press_keys", ["keys": "return"]), step("wait"), step("open_url", ["url": "http://localhost:3000"])]) == "Opens Terminal, types “npm run dev”, presses return and opens localhost:3000")
    #expect(words([step("open_app", ["name": "A"]), step("open_app", ["name": "B"]), step("open_app", ["name": "C"]), step("open_app", ["name": "D"])], limit: 3) == "Opens A, opens B and 2 more steps")
    #expect(words([step("wait")]) == "Nothing it can show")
}

@MainActor @Test func routinesAreSealed() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID())"), defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "vault-\(UUID())"))
    defer { try? FileManager.default.removeItem(at: folder) }
    defaults.set([["words": "open my notes", "steps": #"[{"tool":"open_app","args":{"name":"Notes"}}]"#, "say": "Here."]], forKey: SavedRoutines.key)
    let vault = SavedRoutines.Vault(file: folder.appendingPathComponent("r.sealed"), secret: ReactionLog.Secret())
    let store = SavedRoutines(defaults: defaults, vault: vault)
    #expect(store.all.count == 1 && defaults.object(forKey: SavedRoutines.key) == nil)   // moved over from the open settings
    store.learn(Routine(request: "open Sam's page", steps: [step("open_url", ["url": "https://example.com/sam"])], say: "Here."), front: "com.apple.Safari")
    store.keep()
    let raw = try Data(contentsOf: vault.file), rights = try FileManager.default.attributesOfItem(atPath: vault.file.path)[.posixPermissions] as? Int
    #expect(raw.range(of: Data("sam".utf8)) == nil && raw.range(of: Data("open_app".utf8)) == nil && rights == 0o600)
    #expect(SavedRoutines(defaults: defaults, vault: vault).all == store.all && store.all.count == 2)
    #expect(String(decoding: try store.export(), as: UTF8.self).contains("open Sam's page"))
    // With another key nothing is read, and nothing is written over it either.
    let locked = SavedRoutines(defaults: defaults, vault: .init(file: vault.file, secret: ReactionLog.Secret()))
    #expect(locked.all.isEmpty && locked.problem != nil)
    locked.learn(Routine(request: "open the calendar thing", steps: [step("open_app", ["name": "Calendar"])], say: "")); locked.keep()
    #expect(try Data(contentsOf: vault.file) == raw)
}

@MainActor @Test func theListCanBeSearched() throws {
    let (store, _) = try makeStore()
    store.learn(Routine(request: "morning notes", steps: opensNotes, say: "Here."))
    store.learn(Routine(request: "open my calendar please", steps: [step("open_app", ["name": "Calendar"])], say: "Here."))
    #expect(RoutineList.found("notes", in: store.all).count == 1 && RoutineList.found("calendar OPEN", in: store.all).count == 1 && RoutineList.found(" ", in: store.all).count == 2 && RoutineList.found("nothing", in: store.all).isEmpty)
}

@MainActor @Test func resettingNamesBothThings() {
    #expect(RoutineSettings.resetText(21).contains("notes") && RoutineSettings.resetText(21).contains("21 saved routines") && RoutineSettings.resetText(1).contains("1 saved routine."))
}

extension SharedAgentTests {
    /// A pretend Mac and an AI whose answers the test gives.
    @MainActor private final class Scene {
        let mac = PretendMac(), agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, relearn = Relearn.shared, routines = SavedRoutines.shared
        private let path = AppSettings.shared.claudePath, claude: URL
        var heard: String { (try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "" }

        init() throws {
            claude = try makeClaude("exec cat >> \"$0.heard\"")
            (settings.claudePath, settings.speakReplies, session.phase, session.reply) = (claude.path, false, .idle, nil)
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
            Tools.standIn = { [mac] in await mac.run($0, $1) }
            routines.learn(Routine(request: "Open my notes", steps: opensNotes, say: "Here."))
        }
        func end() {
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll(); relearn.clearOutcome()
            (Tools.standIn, settings.claudePath, settings.speakReplies, session.phase, session.reply) = (nil, path, true, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        var saved: SavedRoutine { routines.all[0] }
        func says(_ block: [String: Any]) { agent.handle(["type": "assistant", "message": ["content": [block]]]) }
        func acts(_ steps: [[String: Any]], again: Bool = true) async {
            says(["type": "tool_use", "id": "a", "name": "mcp__aurafall__do_steps"])
            _ = await Tools.call("do_steps", ["steps": steps, "say": "New.", "again": again])
        }
        func result(_ more: [String: Any] = [:]) { agent.handle(["type": "result"].merging(more) { $1 }) }
        func begin(_ request: String = "Open Safari please") async { #expect(await relearn.start(saved, request: request) == nil && relearn.running == "open my notes") }
    }
    private static var opensSafari: [[String: Any]] { [step("open_app", ["name": "Safari"])] }

    @MainActor @Test func relearningReplacesTheSteps() async throws {
        let scene = try Scene(); defer { scene.end() }
        await scene.begin("Open Safari")   // a built-in command, which must not take it
        #expect(scene.session.phase == .thinking && scene.mac.actions.isEmpty && scene.session.currentRequest == "Open Safari")   // which is what Teach goes by
        #expect(await AppControl.waitUntil(5) { scene.heard.contains("Open Safari") && scene.heard.contains("planned afresh") })
        await scene.acts(Self.opensSafari)
        #expect(scene.saved.fields["say"] == "Here.")   // not before it has been checked
        scene.says(["type": "text", "text": "ok"]); scene.result()
        #expect(scene.routines.all.count == 1 && scene.saved.phrase == "Open my notes" && scene.saved.request == "Open Safari" && scene.saved.fields["say"] == "New.")
        #expect(scene.relearn.running == nil && scene.relearn.outcome?.isGood == true)

        // The same words now run the new steps, without the AI.
        let before = scene.heard, count = scene.mac.actions.count
        scene.session.submit("open my notes")
        #expect(await AppControl.waitUntil(5) { !scene.session.isWorking })
        #expect(scene.mac.actions.count > count && scene.mac.front == "Safari" && scene.session.reply == "New." && scene.heard == before)
    }

    @MainActor @Test func theOldStepsStayIfRelearningFails() async throws {
        let scene = try Scene(); defer { scene.end() }
        let old = scene.saved
        func isKept(_ why: String) -> Bool { scene.saved == old && scene.routines.all.count == 1 && scene.relearn.running == nil && scene.relearn.outcome?.isGood == false && scene.relearn.outcome?.text.contains(why) == true }

        await scene.begin(); scene.says(["type": "text", "text": "Which one?"]); scene.result()
        #expect(isKept("only answered") && scene.session.reply?.contains("Which one?") == true && scene.session.reply?.contains("still saved") == true)
        await scene.begin(); await scene.acts(Self.opensSafari, again: false); scene.result()
        #expect(isKept("other steps"))
        await scene.begin(); await scene.acts(Self.opensSafari); scene.says(["type": "text", "text": "It didn't work."]); scene.result()
        #expect(isKept("work out"))
        await scene.begin(); await scene.acts([step("open_app", ["name": "Terminal"]), step("type_text", ["text": "git push"])]); scene.result()
        #expect(isKept("safely"))
        await scene.begin(); scene.says(["type": "tool_use", "id": "b", "name": "mcp__aurafall__screenshot"]); await scene.acts(Self.opensSafari); scene.result()
        #expect(isKept("more than one go"))
        await scene.begin(); scene.result(["is_error": true, "result": "No."])
        #expect(isKept("didn't work"))
        scene.session.phase = .idle
        await scene.begin(); scene.session.stop()
        #expect(isKept("stopped"))

        #expect(await scene.relearn.start(old, request: "do that again") != nil && scene.relearn.running == nil)   // never sent
        scene.session.phase = .thinking
        #expect(await scene.relearn.start(old, request: "Open Safari")?.contains("busy") == true)
    }

    @MainActor @Test func nothingElseTakesPartInRelearning() async throws {
        let scene = try Scene(); defer { scene.end() }
        let old = scene.saved
        await scene.begin()
        scene.agent.send("something else entirely")   // while the first is under way
        #expect(scene.relearn.running == nil && scene.relearn.outcome?.text.contains("something else") == true)
        await scene.acts(Self.opensSafari); scene.result()
        #expect(scene.saved == old || scene.routines.all.contains(old))

        // Forgotten or renamed meanwhile: what the user did last counts.
        for change in [{ scene.routines.forget("open my notes") }, { _ = scene.routines.rename(scene.routines.with("open my notes")!, to: "Morning setup") }] {
            Routine.forgetAll(); scene.agent.interrupt(); scene.session.phase = .idle
            scene.routines.learn(Routine(request: "Open my notes", steps: opensNotes, say: "Here."))
            await scene.begin()
            await scene.acts(Self.opensSafari)
            change()
            let left = scene.routines.all
            scene.result()
            #expect(scene.routines.all == left && scene.relearn.outcome?.isGood == false)
        }
    }

    /// Rules about Instagram still count for "morning setup", if that is what it opens.
    @MainActor @Test func whatWasTaughtGoesByTheRequestBehindAPhrase() async throws {
        let scene = try Scene(); defer { scene.end() }
        #expect(scene.routines.rename(scene.saved, to: "Morning setup") == nil)
        scene.session.submit("morning setup")
        #expect(scene.session.currentRequest == "Open my notes")
        #expect(await AppControl.waitUntil(5) { !scene.session.isWorking })
        #expect(scene.mac.front == "Notes" && scene.session.reply == "Here." && scene.routines.source(of: "Morning setup!") == "Open my notes" && scene.routines.source(of: "open my notes") == nil)
    }

    /// With a phrase of its own the AI wouldn't know what is meant, when the steps no longer work.
    @MainActor @Test func aRenamedRoutineThatFailsTellsTheAIWhatWasMeant() async throws {
        let scene = try Scene(); defer { scene.end() }
        scene.routines.learn(Routine(request: "Open the calendar page", steps: [step("open_url", ["url": "nowhere"]), step("open_app", ["name": "Notes"])], say: "x"), front: "a.b.c")
        #expect(scene.routines.rename(scene.saved, to: "Morning setup") == nil)
        Tools.standIn = { name, _ in ToolResult(text: name == "open_app" ? "gone" : "ok", isError: name == "open_app") }
        scene.session.submit("Morning setup")
        #expect(await AppControl.waitUntil(5) { scene.heard.contains("By this the user means: Open my notes") })
        #expect(scene.routines.with("morning setup")?.fields["failures"] == "1" && scene.routines.all.count == 2)   // it can happen once
        scene.agent.interrupt(); scene.session.phase = .idle
        scene.session.submit("Morning setup")
        #expect(await AppControl.waitUntil(5) { scene.routines.with("morning setup") == nil } && scene.routines.all.count == 1)
    }
}

/// Draws the pages into files, to look at. Opt-in: AURAFALL_DRAW=/tmp swift test --filter drawsSavedRoutines
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsSavedRoutines() throws {
    let (empty, _) = try makeStore(), (store, _) = try makeStore([["words": "show my reading list", "steps": #"[{"tool":"browser_navigate","args":{"url":"https://example.com/list","browser":"Safari"}}]"#, "say": "Here."]])
    store.learn(Routine(request: "Start the dev server", steps: [step("open_app", ["name": "Terminal"]), step("type_text", ["text": "npm run dev"]), step("press_keys", ["keys": "return"]), step("open_url", ["url": "http://localhost:3000"])], say: "x"))
    store.learn(Routine(request: "Put my notes on the left and open the page for the weekly meeting with the whole team, please", steps: [step("window_action", ["app": "Notes", "action": "tile_left"])], say: "x"))
    store.learn(Routine(request: "Open my notes", steps: opensNotes, say: "x"))
    Relearn.shared.refuse(store.all[1], "It took more than one go, and only steps done in one go can be saved. The old steps are still saved.")
    defer { Relearn.shared.clearOutcome() }
    func draw(_ name: String, _ size: NSSize, dark: Bool = false, _ view: some View) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environmentObject(AppSettings.shared).tint(Brand.coral))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date() + 0.7)
        let content = window.contentView!, picture = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!).appendingPathComponent(name + ".png"))
    }
    func opens(_ words: String, _ url: String) { store.learn(Routine(request: words, steps: [step("open_url", ["url": url])], say: "Here.")) }
    for (name, text) in [("Sam", "hello"), ("Alex", "good night")] {
        store.learn(Routine(request: "text \(name) on Instagram \(text)", steps: [step("open_url", ["url": "https://www.instagram.com/direct/inbox/"]), step("press_when_shown", ["name": "Search"]), step("type_text", ["text": name]), step("press_keys", ["keys": "return"]), step("confirm_action", ["description": "x", "kind": "sending", "steps": [step("type_text", ["text": text]), step("press_keys", ["keys": "return"])]])], say: "Sent."))
    }
    for _ in 0..<12 { store.used("text Kim on Instagram hi there") }
    for n in ["news", "weather", "sports", "music", "films", "recipes", "maps", "trains", "stocks"] { opens("show me the \(n) page of mine", "https://\(n).example.com/") }
    try draw("routines", NSSize(width: 600, height: 900), Form { RoutineSettings(routines: store); RoutineList(routines: store, isOpen: true, opened: ["text {1} on instagram {2}"]) }.settingsPage("General"))
    try draw("routines-dark", NSSize(width: 600, height: 900), dark: true, Form { Section("Routines") { RoutineList(routines: store, isOpen: true, opened: ["text {1} on instagram {2}"]) } }.settingsPage("General"))
    try draw("routines-empty", NSSize(width: 500, height: 200), Form { Section("Memory") { RoutineList(routines: empty, isOpen: true) } }.settingsPage("General"))
    try draw("routines-memory", NSSize(width: 500, height: 200), Form { RoutineSettings(routines: store); RoutineSettings(routines: store) }.settingsPage("General"))
    try draw("routines-edit", NSSize(width: 460, height: 290), PhraseEditor(saved: store.all[1], routines: store))
    try draw("routines-relearn", NSSize(width: 460, height: 290), RelearnSheet(saved: store.all[1]))
}

/// Real Claude, pretend Mac: does planning the steps afresh give steps that can be kept? Opt-in: AURAFALL_E2E=1 swift test --filter e2eRelearning
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eRelearning() async throws {
    let mac = PretendMac(), session = Session.shared, agent = Agent.shared, routines = SavedRoutines.shared, relearn = Relearn.shared
    AppSettings.shared.speakReplies = false
    Tools.standIn = { await mac.run($0, $1) }
    defer { Tools.standIn = nil; AppSettings.shared.speakReplies = true; agent.interrupt(); Agent.clearHistory(); Routine.forgetAll(); relearn.clearOutcome() }
    if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
    agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
    routines.learn(Routine(request: "Start the dev server", steps: opensNotes, say: "Old."))
    agent.prewarm()
    #expect(await AppControl.waitUntil(60) { !agent.warming })
    #expect(await relearn.start(routines.all[0], request: "Start the dev server in Terminal and open it in Chrome") == nil)
    #expect(await AppControl.waitUntil(75) { relearn.running == nil })
    print("RELEARNED \(relearn.outcome?.text ?? "nil")\t\(session.reply ?? "nil")\t\(routines.all[0].summary())\t\(mac.log.map(\.name))")
    #expect(mac.shell.isServing && routines.all.count == 1 && routines.all[0].phrase == "Start the dev server" && relearn.outcome?.isGood == true)
}

// MARK: Other words for the same

private func opensApp(_ app: String) -> [[String: Any]] { [step("open_app", ["name": app])] }

@MainActor @Test func otherWordsForTheSameStepsAreRemembered() throws {
    let store = SavedRoutines(defaults: try #require(UserDefaults(suiteName: "routines-\(UUID())")))
    func learn(_ request: String, _ app: String, _ say: String = "Done.") { store.learn(Routine(request: request, steps: opensApp(app), say: say)) }
    learn("bring up my calendar thing", "Calendar")
    learn("take me to what I have today", "Calendar")
    #expect(store.all.count == 1 && store.all[0].others == ["take me to what I have today"])
    #expect(store.replay("take me to, uh, what I have today")?.say == "Done." && store.replay("bring up my calendar thing") != nil)
    #expect(store.replay("take me to what I have tomorrow") == nil)   // nothing is guessed
    learn("把我的日历拿出来", "Calendar", "好了。")   // or it would answer in English
    learn("bring up my mail thing", "Mail")
    #expect(store.all.count == 3)
    // The words come to mean something else.
    learn("take me to what I have today", "Mail")
    #expect(store.all.count == 3 && store.with("bring up my calendar thing")?.others == [] && store.with("bring up my mail thing")?.others == ["take me to what I have today"])
    store.forgetWording(Routine.words("take me to what I have today"))
    #expect(store.all.count == 3 && store.replay("take me to what I have today") == nil && store.replay("bring up my mail thing") != nil)
    store.forgetWording(Routine.words("bring up my mail thing"))
    #expect(store.all.count == 2)
}

@MainActor @Test func olderRoutinesAreTidiedOnce() throws {
    let defaults = try #require(UserDefaults(suiteName: "routines-\(UUID())"))
    func old(_ words: String, _ app: String, _ say: String = "Done.") -> [String: String] { ["words": words, "steps": #"[{"tool":"open_app","args":{"name":"\#(app)"}}]"#, "say": say] }
    defaults.set([old("go to my uh go to my planner", "Calendar"), old("back to the planner", "Calendar"), old("嗯 回到日历", "Calendar", "好了"), old("go to my planner", "Mail")], forKey: SavedRoutines.key)
    let store = SavedRoutines(defaults: defaults)
    store.tidy()
    #expect(store.all.map(\.words) == ["back to the planner", "回到日历", "go to my planner"])   // said twice, the later one counts
    #expect(store.replay("Go to my planner.")?.steps.first.flatMap { ($0["args"] as? [String: Any])?["name"] as? String } == "Mail")
    let before = store.all
    store.tidy()
    #expect(store.all == before && SavedRoutines(defaults: defaults).all == before)
}

@Test func hesitatingChangesNoRoutine() {
    for (said, meant) in [("go to my, uh, go to my Instagram", "go to my instagram"), ("Go to, go to Orca", "go to orca"), ("um open the the big one", "open the big one"), ("嗯 回到日历", "回到日历"), ("嗯，回到日历", "回到日历")] { #expect(Routine.words(said) == meant) }
    for text in ["next page next page", "press tab tab", "type ha ha", "close tab close tab", "scroll down scroll down", "um"] { #expect(Routine.words(text) == text) }
}
