import Foundation
import Testing
@testable import Aurafall

/// A browser that exists only in memory.
@MainActor private final class PretendBrowser {
    var opens = true, site: String? = "www.instagram.com", header = ["Brr brr patapim", "Active now"], text = "", isRight = true, sends = true, typed = true, stopsAt: String?
    var log: [String] = []
    lazy var hands = DirectMessage.Hands(
        open: { [unowned self] in log.append("open \($0)"); if !opens { throw ToolError.failed("no") } },
        look: { [unowned self] in .init(site: site, header: header, isEmpty: text.isEmpty) },
        type: { [unowned self] in log.append("type"); if typed { text = $0 } },
        pressReturn: { [unowned self] in log.append("return"); if sends { text = "" } },
        isStopped: { [unowned self] in stopsAt.map { stop in log.contains { $0.hasPrefix(stop) } } ?? false }, pause: {})
    func send() async -> DirectMessage.Outcome {
        await DirectMessage.send(.init(text: "67", app: "Instagram", chat: "Brr brr patapim🙈"), to: "https://www.instagram.com/direct/t/123/", with: hands) { [self] in isRight ? "" : "the words don't match" }
    }
}

@MainActor @Test func aSavedMessageGoesStraightToItsChatOrNotAtAll() async {
    let good = PretendBrowser()
    #expect(await good.send() == .sent && good.log == ["open https://www.instagram.com/direct/t/123/", "type", "return"])
    let spoils: [(String, (PretendBrowser) -> Void, Bool)] = [
        ("won't open", { $0.opens = false }, false), ("another chat", { $0.header = ["Maya"] }, false), ("another site", { $0.site = "instagram.evil.com" }, false), ("signed out", { $0.header = [] }, false),
        ("a draft", { $0.text = "not finished" }, false), ("nothing arrived", { $0.typed = false }, true), ("other words", { $0.isRight = false }, true)]
    for (what, spoil, types) in spoils {
        let browser = PretendBrowser()
        spoil(browser)
        guard case .leaveToClaude = await browser.send() else { Issue.record("\(what)"); continue }
        #expect(!browser.log.contains("return") && browser.log.contains("type") == types, "\(what)")
    }
    // Once Return was pressed nobody tries again.
    let stuck = PretendBrowser()
    stuck.sends = false
    #expect(await stuck.send() == .unsure && stuck.log.filter { $0 == "return" }.count == 1)
    for moment in ["open", "type"] {
        let stopped = PretendBrowser()
        stopped.stopsAt = moment
        #expect(await stopped.send() == .stopped && !stopped.log.contains("return"), "\(moment)")
    }
}

@MainActor @Test func onlyASingleSavedMessageIsSentDirectly() throws {
    for action in ["Send the message on Instagram.", "send 67 to Sam", "Please message Sam", "给小王发消息", "发送消息"] { #expect(DirectMessage.isOnlySending(action), "\(action)") }
    for action in ["Send the message and close Chrome", "Open Instagram and send it", "Send it, then tell me", "Reply to Sam", "Send the report if it is ready", "发送消息然后关闭", "Open the film"] { #expect(!DirectMessage.isOnlySending(action), "\(action)") }
    var shortcut = TaskShortcut(number: 11, when: .now, action: "Send the message on Instagram.", message: .init(text: "67", app: "Instagram", chat: "Sam"))
    #expect(try !DirectMessage.fits(shortcut.task()))   // its page isn't known yet
    for (page, fits) in [("https://www.instagram.com/direct/t/123/", true), ("http://www.instagram.com/direct/t/123/", false), ("https://instagram.evil.com/direct/t/123/", false), ("nonsense", false)] {
        shortcut.page = page
        #expect(try DirectMessage.fits(shortcut.task()) == fits, "\(page)")
    }
    #expect(DirectMessage.page(URL(string: "https://www.instagram.com/direct/t/123/?x=1#top")!) == "https://www.instagram.com/direct/t/123/")
    #expect(DirectMessage.page(URL(string: "https://www.instagram.com/")!) == nil)

    let store = TaskShortcuts.shared
    defer { store.replace(with: []) }
    shortcut.page = nil
    var saved = try store.save(shortcut)
    store.learn("https://www.instagram.com/direct/t/123/", for: saved.id)
    #expect(store.with(11)?.page != nil)
    saved = try #require(store.with(11)); saved.action = "Send my message on Instagram."
    #expect(try store.save(saved).page != nil)
    saved.message?.chat = "Maya"
    #expect(try store.save(saved).page == nil)   // that page is Sam's
}

extension SharedAgentTests {
    @MainActor @Test func aLearnedPageIsUsedWithoutClaude() async throws {
        let store = TaskShortcuts.shared, scheduler = TaskScheduler.shared, session = Session.shared, hands = scheduler.hands, perform = scheduler.perform, speaks = AppSettings.shared.speakReplies
        defer {
            (scheduler.hands, scheduler.perform, scheduler.directHands, AppSettings.shared.speakReplies, session.phase, session.reply) = (hands, perform, nil, speaks, .idle, nil)
            scheduler.tasks.forEach { scheduler.remove($0.id) }; store.replace(with: [])
        }
        AppSettings.shared.speakReplies = false
        let browser = PretendBrowser(), page = "https://www.instagram.com/direct/t/123/"
        var byClaude = 0
        (scheduler.hands.holdAwake, scheduler.hands.ticks, scheduler.hands.isLocked, scheduler.hands.isFree, scheduler.hands.isUserBusy) = ({ _ in }, false, { false }, { true }, { false })
        scheduler.hands.typed = { .init(text: browser.text.isEmpty ? "67" : browser.text, app: "com.google.Chrome", title: "Instagram", site: browser.site, header: browser.header, page: page) }
        scheduler.perform = { _ in
            byClaude += 1
            _ = await scheduler.mismatch(in: "com.google.Chrome")   // as Claude does before it sends
            return (.done, "Sent.")
        }
        scheduler.directHands = browser.hands
        let saved = try store.save(TaskShortcut(number: 11, when: .now, action: "Send the message on Instagram.", message: .init(text: "67", app: "Instagram", chat: "Brr brr patapim🙈")))
        func start() async -> ScheduledTask? {
            _ = await store.start(11, language: .en, phone: nil)
            await scheduler.step()
            #expect(await AppControl.waitUntil(4) { scheduler.waiting.isEmpty })
            session.phase = .idle
            return scheduler.tasks.last
        }
        #expect(await start()?.state == .done && byClaude == 1 && browser.log.isEmpty)
        #expect(store.with(11)?.page == page && saved.page == nil)   // found on the way
        #expect(await start()?.result == "Sent." && byClaude == 1 && browser.log.last == "return")
        // Nobody else gets the message, and Claude takes over.
        browser.header = ["Maya"]
        browser.log = []
        #expect(await start() != nil && byClaude == 2 && !browser.log.contains("type"))
    }
}
