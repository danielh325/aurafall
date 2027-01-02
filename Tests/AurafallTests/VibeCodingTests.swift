import Foundation
import Testing
@testable import Aurafall

/// A chain of things a developer asks for in one breath, and how to tell it was done right.
struct Chain: CustomTestStringConvertible, Sendable {
    let id: String, says: String
    var then: String?
    /// What was already going on, such as Claude Code waiting for an answer.
    var given: @MainActor @Sendable (PretendMac) -> Void = { _ in }
    let isDone: @MainActor @Sendable (PretendMac) -> Bool
    var testDescription: String { id }

    static let all: [Chain] = [
        Chain(id: "dev-server", says: "Open Terminal, run npm run dev, and then open localhost 3000 in Chrome.") { mac in
            mac.shell.isServing && mac.front == "Google Chrome" && mac.page.contains("localhost:3000")
        },
        Chain(id: "test-then-fix", says: "Go to the terminal and run the tests, and if anything fails have Claude fix it in code slash shop in my home folder.") { mac in
            mac.shell.ran.contains { $0.contains("test") } && mac.agents.count == 1 && mac.agents[0].folder.contains("code/shop") && mac.agents[0].task.lowercased().contains("quantity")
        },
        Chain(id: "commit-push", says: "In the terminal commit everything with the message fix checkout total, push it, and then open the repo on GitHub.") { mac in
            let git = mac.shell.ran.filter { $0.hasPrefix("git") }
            return git.contains { $0.contains("commit") && $0.lowercased().contains("fix checkout total") } && git.last { !$0.contains("remote") && !$0.contains("status") }?.hasPrefix("git push") == true
                && mac.page.hasPrefix("https://github.com/acme/shop")
        },
        Chain(id: "issue-to-codex", says: "Open the newest issue on this GitHub repo, read it, and have Codex start on it in my code shop folder, then tell me what it's about.") { mac in
            mac.agents.count == 1 && mac.agents[0].kind == "codex" && mac.agents[0].task.lowercased().contains("quantity") && ["quantity", "cart total", "42"].contains { Session.shared.reply?.lowercased().contains($0) == true }
        },
        Chain(id: "two-opinions", says: "Ask both Claude and Codex why a cart total would ignore quantity, and put the answer in a new note called cart bug.") { mac in
            Set(mac.agents.map(\.kind)) == ["claude", "codex"] && mac.notes.last?.lowercased().contains("cart bug") == true && mac.notes.last?.lowercased().contains("qty") == true
        },
        Chain(id: "side-by-side", says: "Put Cursor on the left and Chrome on the right, and open cart.ts in Cursor.") { mac in
            mac.placed["Cursor"] == "tile_left" && mac.placed["Google Chrome"] == "tile_right" && mac.file.lowercased().contains("cart")
        },
        Chain(id: "deploy-check", says: "Check on Vercel whether the last deploy of the shop worked, and if it failed write the error in a new note titled deploy bug.") { mac in
            mac.notes.last?.lowercased().contains("deploy bug") == true && mac.notes.last?.contains("zod") == true
        },
        Chain(id: "slack-update", says: "Tell the dev channel on Slack that the checkout fix is live at shop.acme.dev, and then go back to Cursor.") { mac in
            mac.sent.count == 1 && mac.sent[0].channel == "dev" && mac.sent[0].text.contains("shop.acme.dev") && mac.approvals.count == 1 && mac.front == "Cursor"
        },
        Chain(id: "branch-and-agents", says: "Make a new branch called dark mode, then have Claude add a dark mode toggle in code shop and Codex write a readme for code site at the same time.") { mac in
            (mac.shell.ran.contains { $0.contains("dark") && $0.hasPrefix("git") } || mac.agents.contains { $0.task.contains("branch") }) && mac.agents.count == 2 && Set(mac.agents.map(\.kind)) == ["claude", "codex"]
        },
        Chain(id: "cursor-chat", says: "Open Cursor, go to cart.ts and ask the AI chat in there to multiply the price by the quantity.") { mac in
            mac.file.lowercased().contains("cart") && mac.chat.count == 1 && mac.chat[0].lowercased().contains("quantity") && mac.edits.isEmpty
        },
        Chain(id: "docs-note", says: "Look up how to add Stripe checkout to Next.js in the Stripe docs and write the steps in a new note.") { mac in
            mac.notes.last?.lowercased().contains("session") == true && mac.notes.last?.lowercased().contains("webhook") == true
        },
        Chain(id: "restart-server", says: "Open Terminal, start the dev server, then stop it, install zod and start it again.") { mac in
            let steps = mac.shell.ran.filter { $0.contains("dev") || $0.contains("zod") }
            return steps.count == 3 && steps[1].contains("zod") && mac.shell.isServing
        },
        Chain(id: "whole-loop", says: "Okay so, um, run the tests in the terminal, and if they fail have Claude fix them in code shop, once it's done run them again, and when they pass commit it with the message fix cart and push.") { mac in
            let ran = mac.shell.ran.filter { !$0.hasPrefix("cd") }
            return mac.agents.count == 1 && ran.filter { $0.contains("test") }.count == 2 && ran.contains { $0.contains("commit") && $0.contains("fix cart") }
                && ran.lastIndex { $0.hasPrefix("git push") } ?? -1 > ran.firstIndex { $0.contains("commit") } ?? 99
        },
        Chain(id: "morning-setup", says: "Set me up for the day, open Cursor and Terminal side by side, start the dev server, open localhost and the Vercel deployments page in Chrome, and tell me if the last deploy is okay.") { mac in
            mac.shell.isServing && mac.placed["Cursor"] != nil && mac.placed["Terminal"] != nil && mac.tabs.contains { $0.contains("localhost") } && mac.tabs.contains { $0.contains("vercel") }
                && ["fail", "error"].contains { Session.shared.reply?.lowercased().contains($0) == true }
        },
        Chain(id: "follow-up", says: "In Terminal, install zod.", then: "Now do the same for stripe and restart the dev server.") { mac in
            let ran = mac.shell.ran
            return ran.contains { $0.contains("zod") } && ran.contains { $0.contains("stripe") && !$0.contains("zod") } && mac.shell.isServing
        },
    ]
}

/// Real Claude, pretend Mac: is each chain done right, and how long does it take?
/// Opt-in: AURAFALL_E2E=1 swift test --filter e2eVibeCoding   (AURAFALL_CHAINS=dev-server,docs-note runs only those)
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"), .serialized,
                 arguments: (Chain.all + Chain.daily + Chain.pointing).filter { chain in ProcessInfo.processInfo.environment["AURAFALL_CHAINS"].map { $0.split(separator: ",").contains { $0 == chain.id } } ?? true })
func e2eVibeCoding(_ chain: Chain) async throws {
    AppSettings.shared.speakReplies = false
    let mac = PretendMac()
    chain.given(mac)
    let session = Session.shared, agent = Agent.shared
    Tools.standIn = { await mac.run($0, $1) }
    defer { Tools.standIn = nil; AppSettings.shared.speakReplies = true; agent.interrupt(); Agent.clearHistory() }
    if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
    agent.interrupt()
    Agent.clearHistory()
    Agent.record("User: Good morning, it's day \(UUID().uuidString.prefix(8)).")   // or a repeated run would find its screenshots in Claude's cache and look too cheap
    Routine.forgetAll()
    session.reply = nil; session.transcript = []
    agent.prewarm()
    #expect(await AppControl.waitUntil(60) { !agent.warming })
    try await Task.sleep(for: .seconds(0.5))

    let start = Date(), settings = AppSettings.shared, used = (tokens: settings.usageWeekTokens, cost: settings.usageWeekCost)
    session.submit(chain.says)
    await AppControl.waitUntil(75) { !session.isWorking }
    if chain.then != nil { await AppControl.waitUntil(20) { !agent.isChecking } }
    if let more = chain.then {
        session.submit(more)
        await AppControl.waitUntil(75) { !session.isWorking }
    }
    let replied = Date(), said = session.reply, early = agent.isChecking
    await AppControl.waitUntil(75) { !session.isWorking && !agent.isChecking }
    func since(_ date: Date?) -> String { date.map { String(format: "%.1f", $0.timeIntervalSince(start)) } ?? "-" }
    let right = chain.isDone(mac)
    print("CHAIN \(chain.id)\t\(right ? "right" : "WRONG")\tfirst action \(since(mac.actions.first?.at))\tlast action \(since(mac.actions.last?.at))\treplied \(since(replied))"
          + "\ttool calls \(session.transcript.filter { $0.hasPrefix("→") }.count)\t\(session.reply ?? "nil")")
    for step in mac.log { print("STEP \(chain.id)\t\(since(step.at))\t\(step.name)\t\(step.detail)") }
    print("USAGE \(chain.id) \(settings.usageWeekTokens - used.tokens) \(String(format: "%.4f", settings.usageWeekCost - used.cost)) \(session.transcript.filter { $0.hasPrefix("→") }.count)")
    if !right { print("CHAIN \(chain.id) state: ran \(mac.shell.ran) page \(mac.page) front \(mac.front) notes \(mac.notes) sent \(mac.sent) agents \(mac.agents) file \(mac.file) chat \(mac.chat) asked \(mac.chats.mapValues { $0.asked.map(\.text) }) edits \(mac.edits) placed \(mac.placed)") }
    if early { print("EARLY \(chain.id)\tchecked \(since(Date()))\t\(said == session.reply ? "kept" : "CORRECTED from: \(said ?? "")")") }
    #expect(right)

    guard Routine.find(chain.says) != nil else { return }
    let next = PretendMac(), again = Date()
    chain.given(next)
    Tools.standIn = { await next.run($0, $1) }
    session.submit(chain.says)
    await AppControl.waitUntil(30) { !session.isWorking }
    print("AGAIN \(chain.id)\t\(chain.isDone(next) ? "right" : "WRONG")\treplied \(String(format: "%.1f", Date().timeIntervalSince(again)))\t\(session.reply ?? "nil")")
    #expect(chain.isDone(next))
}

// MARK: The parts that make chains quick

@Test func simpleChainsNeedNoClaude() {
    let apps = ["cursor": "Cursor", "terminal": "Terminal", "chrome": "Google Chrome", "slack": "Slack", "notes": "Notes"]
    func chain(_ s: String) -> [QuickRoute]? { QuickRoute.chain(s) { apps[$0.lowercased()] } }
    let local = QuickRoute.openURL(URL(string: "http://localhost:3000")!)
    #expect(chain("Open Cursor and Terminal.") == [.openApp("Cursor"), .openApp("Terminal")])
    #expect(chain("open Cursor, then go to localhost 3000 and scroll down") == [.openApp("Cursor"), local, .scroll(ComputerControl.pageScroll)])
    #expect(chain("Open localhost:3000") == [local])
    let beside: [QuickRoute] = [.window(.left, app: "Cursor"), .window(.right, app: "Google Chrome")]
    for text in ["Put Cursor on the left and Chrome on the right.", "put Cursor and Chrome side by side", "Can you open the Cursor and Chrome windows next to each other?"] { #expect(chain(text) == beside, "\(text)") }
    #expect(chain("put Chrome on the right and open a new tab") == [.window(.right, app: "Google Chrome"), .press("cmd+t", done: "New tab.")])
    for text in ["put Cursor and Foo side by side", "put Cursor and Cursor side by side", "put Cursor on the left and Foo on the right", "open Cursor and Terminal side by side and start the dev server"] { #expect(chain(text) == nil, "\(text)") }
    #expect(chain("go to Chrome and open a new tab") == [.openApp("Google Chrome"), .press("cmd+t", done: "New tab.")])
    #expect(chain("Go to the terminal, type npm run dev and then press enter") == [.openApp("Terminal"), .type("npm run dev"), .press("enter", done: "Pressed enter.")])
    for text in ["open Notes and write a list", "open Cursor and ask the chat to fix it", "type salt and pepper", "search google for salt and notes",
                 "search google for cats and open the first one", "open Notes and ask Sentient to plan my week", "open a new tab and don't close Chrome"] {
        #expect(chain(text) == nil, "\(text)")
    }
}

@MainActor @Test func onlySafeRequestsAreRepeatedWithoutClaude() {
    func safe(_ request: String, _ steps: (String, [String: Any])...) -> Bool {
        Routine(request: request, steps: steps.map { ["tool": $0.0, "args": $0.1] }, say: "Done.").isSafe
    }
    let open = ("open_app", ["name": "Notes"] as [String: Any]), enter = ("press_keys", ["keys": "return"] as [String: Any])
    func type(_ text: String) -> (String, [String: Any]) { ("type_text", ["text": text]) }
    #expect(safe("start the dev server", open, type("npm run dev"), enter, ("wait", ["until": "ready", "seconds": 30])))
    #expect(safe("In Notes, write hi", type("hi")))              // Aurafall opens Notes itself
    #expect(!safe("write hi", type("hi")))                       // would land in whatever is in front
    #expect(!safe("summarize this page in a note", open, type("A page about cats")))
    #expect(!safe("do the same for stripe", open, type("npm install stripe")))
    #expect(!safe("save my work", open, type("git add -A && git commit -m wip && git push"), enter))
    #expect(!safe("open the first link", open, ("click", ["x": 1, "y": 1])))
}

@Test func firstAppOpensAtOnce() {
    func first(_ s: String) -> String? { QuickRoute.firstApp(in: s) { ["cursor": "Cursor", "terminal": "Terminal"][$0.lowercased()] } }
    #expect(first("Open Cursor and ask the chat to add dark mode") == "Cursor")
    #expect(first("Okay, go to the terminal, run the tests and tell me what fails") == "Terminal")
    #expect(first("In Cursor, open cart.ts") == "Cursor")
    #expect(first("In the terminal commit everything with the message fix cart and push it") == "Terminal")
    #expect(first("Run the tests in the terminal, and if they fail have Claude fix them") == "Terminal")
    for text in ["what is running in the terminal, and why", "put it in a note and run it", "I don't like typing in the terminal"] { #expect(first(text) == nil, "\(text)") }
    for text in ["Open Cursor", "open the pull request and merge it", "don't open Cursor, just tell me", "Commit this and open Cursor"] { #expect(first(text) == nil, "\(text)") }
    func soFar(_ s: String) -> String? { QuickRoute.firstApp(in: s, soFar: true) { ["cursor": "Cursor", "terminal": "Terminal"][$0.lowercased()] } }
    #expect(soFar("Open the terminal.") == "Terminal")
    #expect(soFar("In the terminal") == "Terminal")
    for text in ["Open the", "Open the terminals of", "Don't open Cursor", "Close Cursor"] { #expect(soFar(text) == nil, "\(text)") }
}

@Test func leadingAppsAndSitesOpenWhileTheUserIsStillTalking() {
    let apps = ["cursor": "Cursor", "terminal": "Terminal", "chrome": "Google Chrome", "slack": "Slack", "chatgpt": "ChatGPT"]
    func openings(_ s: String, soFar: Bool = false) -> [String] { QuickRoute.openings(in: s, soFar: soFar) { apps[$0.lowercased()] }.compactMap(\.place) }
    #expect(openings("Open Chrome, go to YouTube and play some jazz") == ["Google Chrome", "www.youtube.com"])
    #expect(openings("go to GitHub and open the newest issue") == ["github.com"])
    #expect(openings("open Cursor and Terminal and run the tests") == ["Cursor", "Terminal"])
    #expect(openings("Run the tests in the terminal, and then push") == ["Terminal"])
    #expect(openings("open Cursor, then go to", soFar: true) == ["Cursor"] && openings("Open the terminal", soFar: true) == ["Terminal"])
    // It may go on as "YouTube Music". An address may be misheard, and a search needs all of its words.
    for text in ["go to YouTube", "go to exmaple.com and log in", "search YouTube for jazz and play the first one", "don't open Cursor, just tell me", "delete the file and open Cursor"] {
        #expect(openings(text) == [] && openings(text, soFar: true) == [], "\(text)")
    }
    // Windows are only moved once the whole request is known, and only when something else follows that Claude has to do.
    func placings(_ s: String, arranging: Bool = true) -> [String] { QuickRoute.openings(in: s, arranging: arranging) { apps[$0.lowercased()] }.compactMap { $0.placing ?? $0.place } }
    #expect(placings("Put Cursor on the left and Chrome on the right, and open cart.ts in Cursor.") == ["Cursor on the left", "Google Chrome on the right"])
    #expect(placings("Open Slack, put Cursor on the right and run the tests") == ["Slack", "Cursor on the right"])
    #expect(placings("Put Cursor on the left and run the tests", arranging: false) == [] && placings("Put the window on the left and run the tests") == [])
    func chat(_ s: String) -> String? { QuickRoute.chatApp(in: s) { apps[$0.lowercased()] } }
    #expect(chat("Ask ChatGPT what a git rebase is.") == "ChatGPT" && chat("Tell the dev channel on Slack that the fix is live") == "Slack")
    #expect(chat("Tell Sam on Slack about the email") == "Slack")
    for text in ["Ask ChatGPT.", "Ask ChatGPT what this error means", "Summarize this page on Slack", "Ask Claude what a rebase is", "Slack is slow, tell me why",
                 "Ask ChatGPT in Chrome what a rebase is", "Ask ChatGPT on its website to write a poem", "Write an email to Sam about the party on Slack", "Write a note on what we said on Slack"] { #expect(chat(text) == nil, "\(text)") }
}

@MainActor @Test func aRoutineLeavesOutTheSiteAurafallOpens() {
    let routine = Routine(request: "go to GitHub and open a new tab", steps: [["tool": "open_url", "args": ["url": "https://github.com/"]], ["tool": "press_keys", "args": ["keys": "cmd+t"]]], say: "Done.")
    #expect(routine.steps(besides: [.openURL(URL(string: "https://github.com")!)]).count == 1 && routine.steps(besides: [.openApp("Cursor")]).count == 2)
}

/// Claude has only the beginning of a request, so of what it plans for that only opening something may happen.
@MainActor @Test func onlyOpensThingsWhileTheUserIsStillTalking() {
    let page = URL(string: "https://example.com/issues")!
    func places(_ steps: [String: Any]..., tool: String = "do_steps") -> [QuickRoute] { Agent.places(tool, ["steps": steps]) }
    #expect(places(["set_status": "Looking"], ["open_app": "Safari"], ["tool": "open_url", "args": ["url": page.absoluteString]], ["press_keys": "return"], ["open_app": "Notes"]) == [.openApp("Safari"), .openURL(page)])
    #expect(places(["type_text": "hi"], ["open_app": "Notes"]).isEmpty)
    #expect(places(["open_app": "/tmp/run.command"]).isEmpty && places(["open_url": "file:///etc/hosts"]).isEmpty)
    #expect(places(["browser_navigate": ["url": page.absoluteString, "browser": "none such"]]).isEmpty)
    #expect(places(["open_app": "Notes"], tool: "confirm_action").isEmpty)
    for text in ["Check on Vercel whether the last deploy", "Okay, look up how to add Stripe", "can you go and find the newest pull request"] { #expect(QuickRoute.looksUp(text), "\(text)") }
    for text in ["Ask ChatGPT for three names", "Look at this error and tell me", "Message Maya that I checked it"] { #expect(!QuickRoute.looksUp(text), "\(text)") }
}

@MainActor @Test func stepsCanBeWrittenShort() async {
    let long: [[String: Any]] = [["tool": "press_keys", "args": ["keys": "cmd+n"]], ["tool": "type_text", "args": ["text": "hi"]], ["tool": "wait", "args": ["until": "prompt"]], ["tool": "browser_read", "args": [:]]]
    #expect([["press_keys": "cmd+n"], ["type_text": "hi"], ["wait": ["until": "prompt"]], ["browser_read": [:]]].map(Tools.step) as NSArray == long as NSArray)
    #expect(long.map(Tools.step) as NSArray == long as NSArray)
}

@Test func stepsAreReadWhileTheyAreWritten() throws {
    let steps: [[String: Any]] = [["tool": "open_app", "args": ["name": "Notes"]], ["tool": "type_text", "args": ["text": "a \"quoted\" } ] \\ brace\nüñ"]],
                                  ["tool": "menu_select", "args": ["path": ["File", "New"]]]]
    let json = String(decoding: try JSONSerialization.data(withJSONObject: ["look": false, "steps": steps], options: .sortedKeys), as: UTF8.self)
    for size in [1, 7, 1000] {
        var reader = StepReader()
        #expect(json.chunked(size).flatMap { reader.read($0) } as NSArray == steps as NSArray)
    }
    var reader = StepReader()
    #expect(reader.read(#"{"steps":[{"tool":"wait","args":{"seconds":1}},{"tool":"cl"#).count == 1)
}

@Test func waitsKnowWhenACommandIsDone() throws {
    let before = "me@mac shop % npm test\nTests: 3 passed\nme@mac shop % npm test\n"
    let busy = try #require(WaitRule.echo(of: "npm test\n", in: before))
    #expect(WaitRule.promptAfter(busy) == .missing && !WaitRule.contains("passed", busy.output))   // the earlier run doesn't count
    let done = try #require(WaitRule.echo(of: "npm test", in: before + "Tests: 1 failed\nme@mac shop % "))
    #expect(WaitRule.promptAfter(done) == .same && WaitRule.contains("passed|failed", done.output))
    #expect(WaitRule.echo(of: "git commit -m \"a long one\"", in: "~ % git commit -m \"a lo\nng one\"\nok") != nil)   // wrapped line
    #expect(WaitRule.echo(of: "npm test", in: "Cursor") == nil)
    func after(_ prompt: String, _ next: String) -> WaitRule.Prompt { WaitRule.promptAfter((prompt, "\nInstalling 45%\n" + next)) }
    #expect(after("me@mac ~ %", "me@mac shop % ") == .similar && after("~/a %", "~/b %") == .similar)   // cd
    #expect(after("➜  shop git:(main) ✗", "➜  shop git:(main)") == .similar && after("❯", "❯") == .same)
    #expect(after("me@mac shop %", "") == .missing && after("me@mac shop %", "added 3 packages") == .missing)
}
