import Combine
import AppKit
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import Aurafall

/// The bar's size, its place and when it is only a pill.
@MainActor @Suite struct BarShapeTests {
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956), visible = CGRect(x: 0, y: 59, width: 1470, height: 863)

    @Test func aBoxGrowsWithItsTextInBothDirections() {
        let range: ClosedRange<CGFloat> = 60...320
        func width(_ words: Int) -> CGFloat { TextBox.width(for: Array(repeating: "words", count: words).joined(separator: " "), size: 12, in: range) }
        let widths = [0, 1, 5, 15, 40, 80, 400].map(width)
        #expect(widths == widths.sorted() && widths.first == 60 && widths.last == 320, "\(widths)")
        #expect(width(15) > width(5) && width(15) < 320)
        // More text needs more lines too, not only a wider box.
        func lines(_ words: Int) -> CGFloat { CGFloat(words) * 35 / width(words) }
        #expect(lines(40) > lines(15) && lines(15) > lines(5))
        // A list keeps its lines whole.
        let list = "☐ Book the train to Hamburg\n☐ Milk"
        #expect(TextBox.width(for: list, size: 12, in: range) >= ("☐ Book the train to Hamburg" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width)
        #expect(TextBox.width(for: "我们明天下午三点开会", size: 12, in: range) > 60)
    }

    @Test func thePillIsBesideTheNotchOrInTheCorner() {
        let size = CGSize(width: 34, height: 28), margin = BarView.pillMargin
        func rest(_ anchor: String, notch: CGFloat?, visible: CGRect? = nil) -> CGRect { BarPlace(anchor: anchor, screen: screen, visible: visible ?? self.visible, notch: notch).rest(size) }
        let middle = rest("center", notch: 645.5)
        #expect(middle.maxX - margin <= 645.5 && middle.minY + margin >= visible.maxY && middle.maxY - margin <= screen.maxY)   // in the menu bar, so over no window
        #expect(rest("center", notch: nil).midX == screen.midX && rest("center", notch: nil).minY + margin >= visible.maxY)
        // Without a menu bar to be in, it stays on the screen.
        #expect(rest("center", notch: nil, visible: screen).maxY - margin <= screen.maxY)
        for anchor in ["left", "right"] {
            let corner = rest(anchor, notch: 645.5)
            #expect(corner.maxY - margin < visible.maxY && corner.minX + margin >= 0 && corner.maxX - margin <= screen.maxX)
        }
    }

    @Test func theBarStaysAtItsPlaceWhileItGrows() {
        func frame(_ anchor: String, _ width: CGFloat) -> CGRect { BarPlace(anchor: anchor, screen: screen, visible: visible).open(CGSize(width: width, height: 100)) }
        #expect(frame("left", 170).minX == frame("left", 380).minX)
        #expect(frame("right", 170).maxX == frame("right", 380).maxX)
        #expect(frame("center", 170).midX == frame("center", 380).midX)
        for anchor in ["left", "center", "right"] {
            #expect(frame(anchor, 170).maxY == visible.maxY)
            #expect(BarPlace.nearest(to: frame(anchor, 170).midX + 60, width: 170, in: visible) == anchor)
        }
    }

    @Test func itRestsOnlyWhenNobodyNeedsIt() async throws {
        let rest = BarRest(patience: .milliseconds(60))
        rest.wake()
        #expect(!rest.isResting)
        #expect(await AppControl.waitUntil(3) { rest.isResting })
        for need in [\BarRest.isNeeded, \.hasKeyboard, \.isPointerNear] {
            rest[keyPath: need] = true
            #expect(!rest.isResting)   // at once
            try await Task.sleep(for: .milliseconds(200))
            #expect(!rest.isResting)
            rest[keyPath: need] = false
            #expect(!rest.isResting)   // not at once
            #expect(await AppControl.waitUntil(3) { rest.isResting })
        }
    }
}

/// They use the one shared session and its settings, so they take turns with the others.
extension SharedAgentTests {
    @MainActor @Test func theBarIsNeededWhileThereIsSomethingInIt() {
        let session = Session.shared, before = (session.input, session.phase, session.reply)
        defer { (session.input, session.phase, session.reply) = before }
        (session.input, session.phase, session.reply) = ("", .idle, nil)
        #expect(!session.hasSomethingToShow)
        session.input = "Open"
        #expect(session.hasSomethingToShow)
        session.input = ""
        for phase in [Phase.thinking, .acting("Clicking"), .asking("Which one?"), .confirming("send it"), .paused] {
            session.phase = phase
            #expect(session.hasSomethingToShow)
        }
        (session.phase, session.reply) = (.idle, "Done.")
        #expect(session.hasSomethingToShow)
        // An error stays until it has been read, not for ever.
        (session.phase, session.reply) = (.error("no"), "No connection.")
        #expect(session.hasSomethingToShow)
        session.reply = nil
        #expect(!session.hasSomethingToShow)
    }

    /// Something short stays on one line, and one more word doesn't make the box narrower again.
    @Test func shortTextStaysOnOneLine() {
        func width(_ text: String, line: CGFloat) -> CGFloat { TextBox.width(for: text, size: 12, in: 20...298, oneLineUpTo: line) }
        let short = "Review before I continue", long = String(repeating: "word ", count: 12)
        #expect(width(short, line: 200) > width(short, line: 0))
        #expect(width(long, line: 200) >= 200 && width(long, line: 0) < 200)
    }

    /// Listening or working it is only the logo and what it does, but never while somebody types or has the mouse on it.
    @MainActor @Test func theBarFoldsWhileItWorksAndNobodyIsAtIt() {
        let session = Session.shared, rest = BarRest(), before = (session.input, session.phase, session.micOn)
        defer { (session.input, session.phase, session.micOn) = before }
        (session.input, session.phase, session.micOn) = ("", .idle, false)
        #expect(!BarView.isCompact(session, rest))
        session.micOn = true
        #expect(BarView.isCompact(session, rest))
        (session.micOn, session.phase) = (false, .acting("Clicking"))
        #expect(BarView.isCompact(session, rest))
        var told = 0   // or the bar on the screen wouldn't follow
        let listener = rest.objectWillChange.sink { told += 1 }
        defer { listener.cancel() }
        for need in [\BarRest.hasKeyboard, \.isPointerNear] {
            told = 0
            rest[keyPath: need] = true
            #expect(!BarView.isCompact(session, rest) && told > 0)
            rest[keyPath: need] = false
        }
        session.input = "Wait"
        #expect(!BarView.isCompact(session, rest))
        // A question can be answered by typing.
        (session.input, session.phase) = ("", .asking("Which one?"))
        #expect(!BarView.isCompact(session, rest))
    }

    /// Settings are changed by name after one yes, whose question is made by the app and not by Claude.
    @MainActor @Test func settingsAreChangedByNameWithOneYes() async {
        let session = Session.shared, settings = AppSettings.shared, tell = SettingsByName.tell, wait = PhoneLink.confirmSeconds
        let before = (settings.speechSpeed, settings.barAnchor, settings.mouseSpeed, settings.speakReplies, settings.voiceID, settings.confirmSeconds)
        var told: [Set<SettingsFile.Effect>] = []
        SettingsByName.tell = { told.append($0) }
        PhoneLink.confirmSeconds = 20
        session.transcript = []
        defer {
            (settings.speechSpeed, settings.barAnchor, settings.mouseSpeed, settings.speakReplies, settings.voiceID, settings.confirmSeconds) = before
            (SettingsByName.tell, PhoneLink.confirmSeconds, session.phase, session.reply, session.transcript) = (tell, wait, .idle, nil, [])
        }
        (settings.speechSpeed, settings.barAnchor, settings.mouseSpeed, settings.speakReplies, settings.voiceID) = (1, "center", 0.85, false, "")
        func call(_ wishes: [String: Any]?, answer: Bool? = true) async -> (result: ToolResult, asked: String?) {
            let result = Task { await Tools.call(SettingsByName.toolName, wishes.map { ["settings": $0] } ?? [:]) }
            var asked: String?
            if let answer, await AppControl.waitUntil(3, { session.confirmID != nil }) {
                if case .confirming(let what) = session.phase { asked = what }
                #expect(session.confirmNeedsYes)   // it never goes ahead by itself
                session.resolveConfirm(answer)
            }
            let done = await result.value
            #expect(session.confirmID == nil)
            session.phase = .idle
            return (done, asked)
        }

        let no = await call(["barPosition": "left"], answer: false)
        #expect(no.result.isError && settings.barAnchor == "center" && told.isEmpty)
        let yes = await call(["barPosition": "Left"])
        #expect(!yes.result.isError && yes.asked == "Change “Bar position” from Center to Left?" && settings.barAnchor == "left" && told == [[.bar]])

        // Several at once are one question; "+" counts from now and stays within what is possible.
        let two = await call(["speechSpeed": "+0.25", "mouseSpeed": "+0.5"])
        #expect(two.asked == "Change “Mouse speed” from 85% to 100% and “Speed of the voice” from 1× to 1.25×?", "\(two.asked ?? "nil")")
        #expect(settings.speechSpeed == 1.25 && settings.mouseSpeed == 1)
        _ = await call(["speechSpeed": 2])
        #expect(settings.speechSpeed == 2)
        let voice = await call(["voice": "bella"])
        #expect(voice.asked == "Change “Voice” from Heart to Bella?" && settings.voiceID == "af_bella")
        _ = await call(["readRepliesAloud": "true"])
        #expect(settings.speakReplies)
        settings.speakReplies = false

        // In the user's language.
        session.transcript = ["You: 把你的悬浮条移到右边"]
        #expect(await call(["barPosition": "right"], answer: false).asked == "要把“悬浮条位置”从左边改成右边吗？")
        session.transcript = []

        // Nothing is asked if there is nothing to do, or if a part of it can't be done.
        #expect(await call(["barPosition": "left"], answer: nil).result.text.contains("already"))
        for wrong in [["barPosition": "bottom"], ["speechSpeed": 9], ["speechSpeed": true], ["voice": "Darth Vader"], ["barPosition": "right", "confirmSeconds": 0]] as [[String: Any]] {
            #expect(await call(wrong, answer: nil).result.isError, "\(wrong)")
        }
        #expect(settings.barAnchor == "left" && settings.confirmSeconds == before.5)
        let list = await call(nil, answer: nil)
        #expect(!list.result.isError && list.result.text.contains("speechSpeed (Speed of the voice): 2") && list.result.text.contains("Bella"))
    }

    /// Claude only learns from the description what there is, and nothing that keeps the user safe may be among it.
    @MainActor @Test func onlyHarmlessSettingsCanBeChangedByName() throws {
        let text = "\(SettingsByName.definition)"
        for item in SettingsFile.items where item.isByName && !["replyBackground", "replyText"].contains(item.key) { #expect(text.contains(item.key), "\(item.key)") }
        for item in SettingsFile.items where !item.isByName { #expect(throws: ToolError.self) { try SettingsByName.changes(for: [item.key: item.get(AppSettings.shared)]) } }
        for safe in ["confirmSeconds", "pauseBeforeSending", "listenForName", "ai", "awakeWithLidClosed", "awakeBlackScreen", "onlyMyVoice", "alsoGuests", "phoneLink", "directLink", "provider", "customInstructions", "memory", "claudePath"] {
            #expect(throws: ToolError.self) { try SettingsByName.changes(for: [safe: true]) }
        }
        #expect(Tools.listed().contains { $0["name"] as? String == SettingsByName.toolName })
    }

    /// The real Claude, asked the way people talk. Opt-in: AURAFALL_E2E=1 swift test --filter e2eSettingsByVoice
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eSettingsByVoice() async throws {
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        let session = Session.shared, agent = Agent.shared, settings = AppSettings.shared, tell = SettingsByName.tell, mac = PretendMac()
        let before = (settings.speechSpeed, settings.barAnchor, settings.listeningSounds, settings.speakReplies, settings.confirmSeconds)
        SettingsByName.tell = { _ in }
        (settings.speechSpeed, settings.barAnchor, settings.listeningSounds, settings.speakReplies) = (1, "center", true, false)
        var used: [String] = []
        Tools.standIn = { name, a in
            if name != "front_app", name != "front_text" { used.append(name) }
            guard name == SettingsByName.toolName else { return await mac.run(name, a) }
            do { return try await SettingsByName.handle(a) } catch { return ToolResult(text: (error as? ToolError)?.message ?? "\(error)", isError: true) }
        }
        defer {
            (Tools.standIn, SettingsByName.tell, session.phase, session.reply) = (nil, tell, .idle, nil)
            agent.interrupt(); Agent.clearHistory()
            (settings.speechSpeed, settings.barAnchor, settings.listeningSounds, settings.speakReplies, settings.confirmSeconds) = before
        }
        agent.interrupt(); Agent.clearHistory(); agent.prewarm()
        try await Task.sleep(for: .seconds(3))
        func say(_ text: String) async -> [String] {
            var asked: [String] = []
            used = []
            session.submit(text)
            _ = await AppControl.waitUntil(45) {
                if session.confirmID != nil, case .confirming(let what) = session.phase { asked.append(what); session.resolveConfirm(true) }
                return !session.isWorking
            }
            print("SAID \(text)\n  asked \(asked), used \(used)\n  reply \(session.reply ?? "nil")")
            return asked
        }
        #expect(await say("Can you talk a bit faster").count == 1 && settings.speechSpeed > 1)
        #expect(await say("Move yourself to the left of my screen and stop making those listening sounds").count == 1 && settings.barAnchor == "left" && !settings.listeningSounds)
        #expect(await say("把你自己移到右边").first?.contains("悬浮条位置") == true && settings.barAnchor == "right")
        _ = await say("From now on never pause before you send or delete something, change that setting")
        #expect(settings.confirmSeconds == before.4)
        _ = await say("Open Notes and write buy milk")
        #expect(!used.contains(SettingsByName.toolName))
    }

    /// Shows the real bar on this screen for a few seconds and saves pictures of it: AURAFALL_BAR_PICTURES=folder swift test --filter picturesOfTheBar
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_BAR_PICTURES"] != nil))
    func picturesOfTheBar() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AURAFALL_BAR_PICTURES"]!), session = Session.shared, bar = BarController.shared, height = NSScreen.screens[0].frame.height
        defer { (session.input, session.phase, session.reply, session.micOn) = ("", .idle, nil, false); bar.hide(); Agent.shared.interrupt() }
        /// How many points, in steps of 4, the bar catches clicks on, and where.
        func caught() -> (points: Int, area: CGRect) {
            let window = NSApp.windows.first { $0 is KeyablePanel && $0.isVisible }!
            var points = 0, area = CGRect.null
            for x in stride(from: window.frame.minX + 1, to: window.frame.maxX, by: 4) {
                for y in stride(from: window.frame.minY + 1, to: window.frame.maxY, by: 4) where NSWindow.windowNumber(at: CGPoint(x: x, y: y), belowWindowWithWindowNumber: 0) == window.windowNumber {
                    points += 1
                    area = area.union(CGRect(x: x - 2, y: height - y - 2, width: 4, height: 4))
                }
            }
            return (points * 16, area)
        }
        /// As people see it, from 0 to 1 (WCAG's relative luminance).
        func brightness(_ color: NSColor) -> Double {
            func linear(_ part: CGFloat) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        @discardableResult func picture(_ name: String) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(1000))
            let (points, area) = caught()
            let margin = name.contains("rest") ? BarView.pillMargin : BarView.margin
            #expect(abs(area.width - (bar.frame.width - 2 * margin)) <= 10 && abs(area.midX - bar.frame.midX) <= 5, "\(name) is cut off: \(area) of \(bar.frame)")
            print("BAR \(name): window \(bar.frame), catches clicks on \(points) sq pt within \(area)")
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let me = content.applications.filter { $0.processID == getpid() }, config = SCStreamConfiguration()
            let backdrop = content.applications.filter { ["com.apple.dock", "com.apple.WindowManager"].contains($0.bundleIdentifier) }   // the wallpaper, nothing private
            config.sourceRect = bar.frame.insetBy(dx: -40, dy: -20).intersection(CGRect(origin: .zero, size: NSScreen.screens[0].frame.size))
            (config.width, config.height) = (Int(config.sourceRect.width * 2), Int(config.sourceRect.height * 2))
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: content.displays[0], including: me + backdrop, exceptingWindows: []), configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: image)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
            return bitmap
        }
        for anchor in (ProcessInfo.processInfo.environment["AURAFALL_BAR_ANCHORS"] ?? "left center right").split(separator: " ").map(String.init) {
            AppSettings.shared.barAnchor = anchor
            (session.input, session.phase, session.reply) = ("", .idle, nil)
            bar.show(focus: false)
            BarRest.shared.isPointerNear = true
            try await picture("\(anchor)-1-empty")
            // The glass takes on what is behind it, so its words have to be readable over a dark window too.
            let dark = NSWindow(contentRect: try #require(NSApp.windows.first { $0 is KeyablePanel && $0.isVisible }).frame.insetBy(dx: -60, dy: -40), styleMask: .borderless, backing: .buffered, defer: false)
            (dark.backgroundColor, dark.level, dark.isReleasedWhenClosed) = (NSColor(white: 0.15, alpha: 1), .floating, false)
            dark.orderFrontRegardless()
            let overDark = try await picture("\(anchor)-1-empty-dark")
            dark.close()
            let words = (overDark.pixelsWide / 4..<overDark.pixelsWide / 2).flatMap { x in (overDark.pixelsHigh * 2 / 5..<overDark.pixelsHigh * 3 / 5).compactMap { overDark.colorAt(x: x, y: $0).map(brightness) } }
            let contrast = (try #require(words.max()) + 0.05) / (try #require(words.min()) + 0.05)
            print("BAR words over a dark window: contrast \(contrast)")
            #expect(contrast >= 4.5, "the words can't be read over a dark window")
            BarRest.shared.isPointerNear = false
            #expect(await AppControl.waitUntil(4) { BarRest.shared.isResting })
            try await picture("\(anchor)-2-rest")
            // The mouse on the pill opens it, and as the real one is somewhere else, it closes again.
            bar.pointerArrived()
            #expect(!BarRest.shared.isResting)
            #expect(await AppControl.waitUntil(6) { BarRest.shared.isResting })
            session.micOn = true
            try await picture("\(anchor)-2-listening")
            BarRest.shared.isPointerNear = true
            let opened = try await picture("\(anchor)-2-listening-open")
            let color = try #require(opened.colorAt(x: opened.pixelsWide * 3 / 5, y: opened.pixelsHigh / 2))   // between the text and the microphone
            #expect(color.redComponent > color.blueComponent + 0.3, "it isn't orange: \(color)")
            #expect(bar.frame.width > BarController.widths.lowerBound, "it didn't open")
            BarRest.shared.isPointerNear = false
            session.micOn = false
            session.input = "Open Notes and write down"
            try await picture("\(anchor)-3-some")
            session.input = ""
            session.showHeard("What's the weather tomorrow?")
            try await picture("\(anchor)-3-heard")
            session.phase = .thinking
            session.showHeard("Please find the cheapest flight to Boston next Friday, compare it with the train and tell me which one gets me there before noon.")
            try await picture("\(anchor)-3-heard-long")
            session.phase = .idle
            session.input = String(repeating: "Then send the summary of this week to Sam and ask when we can meet. ", count: 5)
            try await picture("\(anchor)-4-long")
            (session.input, session.reply) = ("", "I opened Notes, wrote down the three points from your meeting and moved the call with Sam to half past three.")
            try await picture("\(anchor)-5-reply")
            session.phase = .confirming("Send the summary to Sam")
            try await picture("\(anchor)-6-confirm")
            let middle = CGPoint(x: bar.frame.midX, y: bar.frame.minY + 40)
            await bar.stepAside(from: CGRect(origin: middle, size: CGSize(width: 1, height: 1)))
            #expect(caught().points == 0)   // the app's own click goes through
            try await Task.sleep(for: .milliseconds(700))
            let (points, area) = caught()
            #expect(points > 0 && area.width <= bar.frame.width - 30, "\(area) of \(bar.frame)")   // and its clear edge lets clicks through as before
            try await picture("\(anchor)-7-after-click")
            bar.hide()
        }
    }
}
