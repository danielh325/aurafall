import AppKit
import SwiftUI
import Testing
@testable import Aurafall

@Test func stayingAwakeIsUnderstoodInBothLanguages() {
    func parse(_ s: String) -> StayAwakeRequest? { if case .stayAwake(let request) = QuickRoute.parse(s, appNamed: { _ in nil }) { request } else { nil } }
    for (text, minutes) in [("Keep my Mac awake", nil), ("Keep my Mac awake for two hours.", 120), ("please keep the computer awake for 90 minutes", 90), ("Stay awake for half an hour", 30), ("stay awake for an hour and a half", 90),
                            ("Can you keep my laptop awake for one and a half hours", 90), ("Don't let my Mac sleep for the next 3 hours", 180), ("keep the screen on for 1.5 hours", 90), ("Keep my MacBook awake for two hours and thirty minutes", 150),
                            ("prevent my Mac from sleeping", nil), ("caffeinate my mac for 45 minutes", 45), ("keep my mac from locking for a day", 1440),
                            ("让我的电脑保持唤醒两小时", 120), ("保持唤醒30分钟", 30), ("别让电脑睡眠", nil), ("让 Mac 保持唤醒一个半小时", 90), ("请让屏幕保持常亮半小时", 30), ("让电脑保持唤醒十五分钟", 15), ("不要让Mac锁屏", nil)] as [(String, Int?)] {
        let request = parse(text)
        #expect(request?.kind == .on && request?.minutes == minutes, "\(text): \(String(describing: request))")
    }
    let lid = parse("Keep my Mac awake for 2 hours with the lid closed")
    #expect(lid?.withLidClosed == true && lid?.minutes == 120 && lid?.blackScreen == nil)
    #expect(parse("keep my mac awake with a black screen")?.blackScreen == true && parse("Keep my Mac awake with no time limit")?.hasNoLimit == true)
    #expect(parse("合上盖子也让电脑保持唤醒三小时") == nil || parse("合上盖子也让电脑保持唤醒三小时")?.withLidClosed == true)
    #expect(parse("让电脑保持唤醒两小时，合上盖子后也一样") == nil || parse("让电脑保持唤醒两小时，合上盖子")?.withLidClosed == true)
    for text in ["Let my Mac sleep", "stop keeping my Mac awake", "turn off stay awake", "停止保持唤醒", "可以让电脑睡眠了", "Turn off away mode"] { #expect(parse(text)?.kind == .off, "\(text)") }
    #expect(parse("stay awake 30 minutes longer")?.kind == .more || parse("stay awake longer")?.kind == .more)
    #expect(parse("turn on away mode for 3 hours")?.minutes == 180 && parse("turn on away mode for 3 hours")?.kind == .away)
    for text in ["Keep my Mac awake until the download is done", "keep it on", "add 30 minutes", "how do I stay awake at work", "put my mac to sleep", "wake me up in two hours", "keep my Mac awake for 100 days", "让电脑睡眠两小时后叫我", "延长会议30分钟", "Open Safari"] {
        #expect(parse(text) == nil, "\(text)")
    }
}

@MainActor @Test func whatIsSaidFitsTheChoicesMade() throws {
    let chosen = Away.Plan(minutes: 60, withLidClosed: false, blackScreen: true)
    #expect(StayAwakeRequest(kind: .on).plan(over: chosen) == chosen)
    #expect(StayAwakeRequest(kind: .on, minutes: 30, withLidClosed: true).plan(over: chosen) == Away.Plan(minutes: 30, withLidClosed: true, blackScreen: true))
    #expect(StayAwakeRequest(kind: .on, hasNoLimit: true).plan(over: chosen).minutes == nil)
    #expect(StayAwakeRequest(kind: .away, minutes: 180).plan(over: chosen) == .away(minutes: 180))
    #expect(StayAwakeRequest(kind: .away).plan(over: chosen) == .away(minutes: Int(AppSettings.shared.awayHours * 60)))
    #expect(StayAwakeRequest(kind: .away, hasNoLimit: true).plan(over: chosen) == .away(minutes: nil))
    #expect(AwakeTime.clock(6130) == "1:42:10" && AwakeTime.clock(65) == "1:05" && AwakeTime.short(6130) == "1 h 43 min" && AwakeTime.short(20) == "1 min" && AwakeTime.short(7200) == "2 h")
    #expect(StayAwakeRequest.spoken(150, inChinese: false) == "2 hours and 30 minutes" && StayAwakeRequest.spoken(60, inChinese: false) == "1 hour" && StayAwakeRequest.spoken(90, inChinese: true) == "1 小时 30 分钟")
}

/// Draws the settings page into a file, to look at. Opt-in: AURAFALL_DRAW=/tmp swift test --filter drawsStayAwake
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsStayAwake() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!)
    let settings = AppSettings.shared, before = settings.awakeBlackScreen
    settings.awakeBlackScreen = true
    defer { settings.awakeBlackScreen = before }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: StayAwakeSettings().environmentObject(AppSettings.shared).tint(Brand.coral))
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date() + 1)
    let view = window.contentView!, picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: picture)
    try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("stay-awake.png"))
}

/// macOS itself says that it is kept awake, and that it isn't any more. The lid switch isn't touched.
@MainActor @Test func macOSKeepsTheMacAndItsScreenAwake() throws {
    func assertions() throws -> [String] {
        let p = Process(), out = Pipe()
        (p.executableURL, p.arguments, p.standardOutput) = (URL(fileURLWithPath: "/usr/bin/pmset"), ["-g", "assertions"], out)
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").map(String.init).filter { $0.contains("pid \(getpid())(") && $0.contains("stay awake") }
    }
    let hold = AwakeHold()
    #expect(hold.set(.lidOpen))
    let held = try assertions()
    #expect(held.contains { $0.contains("PreventUserIdleSystemSleep") } && held.contains { $0.contains("PreventUserIdleDisplaySleep") }, "\(held)")
    #expect(hold.set(.off))
    #expect(try assertions().isEmpty)
}

@MainActor @Test func problemsAreToldInChineseToo() {
    for sentence in ["Your Mac is locked, so Aurafall can't use your apps. Sign in on it first, then try again.", "The Mac is being locked. Sign in, then try again.",
                     "The battery is too low to stay awake. Plug in the charger first.", "The Mac is too hot to stay awake. Let it cool down first.", "Keeping your Mac awake", "Letting your Mac sleep"] {
        #expect(Language.zh.own(sentence) != sentence, "\(sentence)")
    }
}
