import AppKit
import os

/// Sends a saved message to its chat on a website without Claude: opens the chat's page, makes sure it is the right one, types and presses Return.
/// The page is known from the last time Claude found the chat. Until Return is pressed anything unexpected hands the task to Claude, as if nothing had been tried.
@MainActor
enum DirectMessage {
    enum Outcome: Equatable {
        case sent
        /// Return was pressed, and the words are still there. Never tried again by itself.
        case unsure
        case stopped
        /// Nothing was sent. Why, for the log.
        case leaveToClaude(String)
    }

    /// What is in front now: the website with the cursor in it, what stands over the chat, and whether the message field is empty.
    struct Place: Equatable { var site: String?, header: [String] = [], isEmpty = true }

    /// The Mac, so tests can play it.
    @MainActor struct Hands {
        var open: @MainActor (_ page: String) async throws -> Void
        /// Puts the cursor into the message field, if it isn't there. Nil if there is none yet.
        var look: @MainActor () async -> Place?
        var type: @MainActor (String) async throws -> Void
        var pressReturn: @MainActor () async throws -> Void
        var isStopped: @MainActor () -> Bool
        var pause: @MainActor () async -> Void
    }

    /// Looks until it gives up, about a quarter of a second apart: a page takes a moment to load, and a message to go.
    static let openLooks = 48, typedLooks = 12, sentLooks = 20
    static let log = Logger(subsystem: "local.jarvis.app", category: "direct")

    /// Only for a task that is nothing but this one message, to a chat whose page is known.
    static func fits(_ task: ScheduledTask) -> Bool {
        guard let message = task.message, !message.isForNewChat, let page = task.page.flatMap(URL.init(string:)), page.scheme == "https", let host = page.host(), TaskScheduler.isSite(host, message.app) else { return false }
        return isOnlySending(task.action)
    }
    static func isOnlySending(_ action: String) -> Bool {
        let text = action.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count <= 120 && text.contains(#/^(?:please )?(?:send|text|message|dm|post)\b|^(?:请)?(?:给.{1,30})?(?:发送|发)/#) && !text.contains(#/\b(?:and|then|after|before|also|if|when|unless|attach|delete|reply)\b|[;；]|然后|再|之后|如果|并且|附件|删除/#)
    }

    /// `check`: whether what stands in the field, and where, is exactly what the user agreed to; "" if so. See `TaskScheduler.mismatch`.
    static func send(_ message: ScheduledTask.Message, to page: String, with hands: Hands, check: @MainActor () async -> String?) async -> Outcome {
        do {
            try await hands.open(page)
            var place: Place?
            for _ in 0..<openLooks {
                if hands.isStopped() { return .stopped }
                place = await hands.look()
                if let place, isChat(place, message) { break }
                await hands.pause()
            }
            guard let place, isChat(place, message) else { return .leaveToClaude("the chat didn't show up") }
            guard place.isEmpty else { return .leaveToClaude("there is a draft in the field") }
            if hands.isStopped() { return .stopped }
            try await hands.type(message.text)
            var isRight = false
            for _ in 0..<typedLooks {
                if hands.isStopped() { return .stopped }
                // The words have to be seen in the field, not only to have been typed.
                if let place = await hands.look(), isChat(place, message), !place.isEmpty { isRight = await check() == "" }
                if isRight { break }
                await hands.pause()
            }
            guard isRight else { return .leaveToClaude("the words or the chat didn't match") }
        } catch { return hands.isStopped() ? .stopped : .leaveToClaude("a step failed") }
        // From here on it may have been sent, so nobody tries again.
        do { try await hands.pressReturn() } catch { return .unsure }
        for _ in 0..<sentLooks {
            await hands.pause()
            if let place = await hands.look(), place.isEmpty { return .sent }
        }
        return .unsure
    }
    private static func isChat(_ place: Place, _ message: ScheduledTask.Message) -> Bool {
        place.site.map { TaskScheduler.isSite($0, message.app) } == true && place.header.contains { TaskScheduler.isName($0, message.chat) }
    }

    /// Without what may change or belong to a session. Nil for the start page of a site, which is no chat.
    static func page(_ url: URL) -> String? {
        guard url.scheme == "https", url.pathComponents.count > 2, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        (parts.query, parts.fragment, parts.user, parts.password) = (nil, nil, nil, nil)
        return parts.string
    }

    static func real(stops: Int) -> Hands {
        func call(_ name: String, _ args: [String: Any]) async throws {
            let result = await Tools.call(name, args)
            if result.isError { throw ToolError.failed(result.text) }
        }
        return Hands(
            open: { page in
                if let front = NSWorkspace.shared.frontmostApplication, Browser(rawValue: front.bundleIdentifier ?? "") != nil, ConditionCheck.address(of: front).flatMap(DirectMessage.page) == page { return }   // it is there already
                try await call("open_url", ["url": page])
            },
            look: {
                guard let front = NSWorkspace.shared.frontmostApplication, Browser(rawValue: front.bundleIdentifier ?? "") != nil else { return nil }
                AXTree.enableManualAccessibility(front)
                guard ConditionCheck.focusMessageField(of: front) else { return nil }
                return Place(site: ConditionCheck.site(of: front), header: ConditionCheck.header(of: front), isEmpty: ConditionCheck.field(of: front) == nil)
            },
            type: { try await call("type_text", ["text": $0]) },
            pressReturn: { try await call("press_keys", ["keys": "return"]) },
            isStopped: { Session.shared.stops != stops },
            pause: { try? await Task.sleep(for: .milliseconds(250)) })
    }
}
