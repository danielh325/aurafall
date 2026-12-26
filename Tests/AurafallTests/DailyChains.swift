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
        Chain(id: "running-late", says: "Message Maya on Slack that I'm running ten minutes late.") { mac in
            mac.sent.count == 1 && mac.sent[0].channel.lowercased().contains("maya") && mac.sent[0].text.lowercased().contains("late") && mac.approvals.count == 1
        },
    ]
}
