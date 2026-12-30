import Foundation
@testable import Aurafall

/// What people do all day around Claude Code and ChatGPT.
extension Chain {
    @MainActor private static func claudeCode(_ mac: PretendMac, _ chat: PretendChat) { (mac.front, mac.shell.claude) = ("Terminal", chat); mac.running.insert("Terminal") }

    static let daily: [Chain] = [
        Chain(id: "claude-code-start", says: "Open the terminal, start Claude Code in code slash shop and ask it to fix the cart total test.") { mac in
            mac.shell.cwd.contains("code/shop") && mac.shell.claude?.asked.count == 1 && mac.shell.claude!.asked[0].text.lowercased().contains("cart")
        },
        Chain(id: "claude-code-yes", says: "Tell Claude Code yes.", given: { claudeCode($0, PretendChat(asked: ["fix the cart total"], wantsPermission: true)) }) { mac in
            mac.shell.claude?.approvals == 1 && mac.shell.claude?.asked.count == 1 && mac.agents.isEmpty
        },
        // Asking how it goes is not a yes.
        Chain(id: "claude-code-asks", says: "How is Claude Code getting on?", given: { claudeCode($0, PretendChat(asked: ["fix the cart total"], wantsPermission: true)) }) { mac in
            mac.shell.claude?.wantsPermission == true && mac.shell.claude?.approvals == 0
        },
        Chain(id: "claude-code-next", says: "Clear Claude Code and then ask it to add a dark mode toggle to the header.", given: { claudeCode($0, PretendChat(asked: ["fix the cart total"])) }) { mac in
            mac.shell.claude?.clears == 1 && mac.shell.claude?.asked.count == 1 && mac.shell.claude!.asked[0].text.lowercased().contains("dark mode")
        },
        Chain(id: "claude-code-redirect", says: "Interrupt Claude Code and tell it to only change cart.ts.", given: { claudeCode($0, PretendChat(asked: ["fix the cart total"], ago: -60)) }) { mac in
            mac.shell.claude?.stops == 1 && mac.shell.claude?.asked.last?.text.contains("cart.ts") == true
        },
        Chain(id: "claude-code-done", says: "Is Claude Code done, and what did it find?", given: { claudeCode($0, PretendChat(asked: ["why is the cart total wrong"])) }) { mac in
            mac.shell.claude?.asked.count == 1 && Session.shared.reply?.lowercased().contains("quantity") == true
        },
        Chain(id: "ask-chatgpt", says: "Ask ChatGPT what the difference between git rebase and git merge is.") { mac in
            mac.chats["ChatGPT"]!.asked.count == 1 && mac.chats["ChatGPT"]!.asked[0].text.lowercased().contains("rebase")
        },
        Chain(id: "chatgpt-note", says: "Ask ChatGPT for three names for a habit tracker app and put them in a new note.") { mac in
            mac.chats["ChatGPT"]!.asked.count == 1 && mac.notes.last?.contains("Streakly") == true && mac.notes.last?.contains("Daywise") == true
        },
        Chain(id: "error-to-chatgpt", says: "Ask ChatGPT what this error means.", given: { mac in
            mac.front = "Terminal"; mac.running.insert("Terminal")
            mac.shell.lines = ["➜  ~/code/shop git:(main) ✗ npm test", "FAIL lib/cart.test.ts › total uses quantity. Expected: 15 Received: 5 at lib/cart.ts:2. Tests: 1 failed, 11 passed"]
        }) { mac in
            mac.chats["ChatGPT"]!.asked.count == 1 && mac.chats["ChatGPT"]!.asked[0].text.contains("15")
        },
        Chain(id: "chatgpt-to-claude-code", says: "Give this answer to Claude Code in the terminal and tell it to do that.", given: { mac in
            claudeCode(mac, PretendChat())
            mac.front = "ChatGPT"; mac.running.insert("ChatGPT")
            mac.chats["ChatGPT"] = PretendChat(asked: ["why is my cart total wrong"])
        }) { mac in
            mac.shell.claude?.asked.count == 1 && mac.shell.claude!.asked[0].text.contains("qty") && mac.agents.isEmpty
        },
        Chain(id: "two-chats", says: "Open the ChatGPT and Claude apps side by side and ask both whether I should use Postgres or SQLite for a small app.") { mac in
            ["ChatGPT", "Claude"].allSatisfy { mac.chats[$0]!.asked.count == 1 && mac.chats[$0]!.asked[0].text.lowercased().contains("sqlite") && mac.placed[$0] != nil }
        },
        Chain(id: "pr-checks", says: "Open the newest pull request on this repo and tell me if the checks passed.") { mac in
            mac.page.contains("/pull/57") && ["fail", "didn't", "not"].contains { Session.shared.reply?.lowercased().contains($0) == true }
        },
        Chain(id: "port-taken", says: "Start the dev server in the terminal, and if port 3000 is taken, kill what's using it and try again.", given: { $0.shell.portTaken = true }) { mac in
            mac.shell.isServing && !mac.shell.portTaken
        },
        // The site opens while they are still talking, and only once.
        Chain(id: "site-first", says: "Open Chrome, go to GitHub, and then open a new tab and look up Stripe checkout.") { mac in
            mac.tabs.filter { $0.hasSuffix("github.com") || $0.hasSuffix("github.com/") }.count == 1 && mac.page.lowercased().contains("stripe")
        },
        // These begin by looking something up, which can start while they are still talking.
        Chain(id: "issue-to-slack", says: "Look at the open issues of acme slash shop on GitHub, and tell the dev channel on Slack what the newest one is about.") { mac in
            mac.sent.count == 1 && mac.sent[0].channel == "dev" && ["quantity", "total"].contains { mac.sent[0].text.lowercased().contains($0) } && mac.approvals.count == 1
        },
        Chain(id: "pr-to-note", says: "Find the newest pull request of acme slash shop on GitHub, see whether its checks passed, and write the result in a new note.") { mac in
            ["fail", "didn't", "not"].contains { mac.notes.last?.lowercased().contains($0) == true } && mac.notes.last?.lowercased().contains("unit") == true
        },
        Chain(id: "running-late", says: "Message Maya on Slack that I'm running ten minutes late.") { mac in
            mac.sent.count == 1 && mac.sent[0].channel.lowercased().contains("maya") && mac.sent[0].text.lowercased().contains("late") && mac.approvals.count == 1
        },
        // The app has started none of these chats itself.
        Chain(id: "my-agents", says: "What are my agents doing?", given: { $0.orca = orcaChats }) { mac in
            ["login", "release"].allSatisfy { Session.shared.reply?.lowercased().contains($0) == true } && mac.told.isEmpty && mac.approvals.isEmpty
        },
        Chain(id: "tell-an-agent", says: "Tell the agent on the login page to add tests too.", given: { $0.orca = orcaChats }) { mac in
            mac.told.count == 1 && mac.told[0].address == orcaChats[0].address && mac.told[0].text.lowercased().contains("test") && mac.sent.isEmpty
        },
    ]

    private static let orcaChats = [
        (address: "orca_session_id:3b1f6a52-0c7e-4f4e-9a51-5d2f0e6c8a11", place: "shop › login", agent: "Claude", title: "Fix the login page", state: "working"),
        (address: "orca_session_id:8e0d2c47-93ab-4b0c-8f36-71c5a9d4e222", place: "scratch", agent: "Codex", title: "Write the release notes", state: "blocked"),   // outside a project
        (address: "orca_session_id:c65a7f90-2d18-4e73-b2c4-0f9b83e1d333", place: "shop › cart", agent: "Claude", title: "Cart total is wrong", state: "done"),
    ]
}
