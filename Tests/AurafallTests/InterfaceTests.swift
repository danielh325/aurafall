import AppKit
import SwiftUI
import Testing
@testable import Aurafall

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/Aurafall").standardizedFileURL
private let chinese = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: sources.appending(path: "../../Assets/zh-Hans.lproj/Localizable.strings").standardizedFileURL), format: nil)) as? [String: String] ?? [:]

/// Every text SwiftUI looks up has a Chinese one: those written as they are, and those with something put into them.
@Test func everyTextHasAChineseOne() throws {
    #expect(chinese.count > 600)
    let same: Set = ["", "AI", "Android", "ChatGPT", "Claude Code", "+30"], call = #/\b(?:Text|Hint|Toggle|Button|Picker|Section|LabeledContent|TextField|SecureField|DatePicker|Label|Tab|ProgressView|tr|help|accessibilityLabel|settingsPage|Link|Menu|button|card|pair)\("((?:[^"\\]|\\[^(])+)"/#
    var seen = 0
    for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
        for match in try String(contentsOf: file, encoding: .utf8).matches(of: call) {
            let key = String(match.1).replacingOccurrences(of: "\\n", with: "\n")
            guard !same.contains(key), key.contains(where: \.isLetter) else { continue }
            seen += 1
            #expect(chinese[key] != nil, "\(file.lastPathComponent): \(key)")
        }
    }
    #expect(seen > 250)
}

@Test func placeholdersStayTheSame() {
    func holders(_ text: String) -> [String] {
        var next = 0
        return text.matches(of: #/%(?:(\d+)\$)?(@|lld|%)/#).compactMap { m in
            if m.2 == "%" { return nil }
            next += 1
            return "\(m.1.map(String.init) ?? "\(next)")\(m.2)"
        }.sorted()
    }
    for (english, text) in chinese { #expect(holders(english) == holders(text), "\(english)") }
}

/// Texts that come from elsewhere in the app and are only translated where they are shown.
@MainActor @Test func namesAndStatesHaveChineseOnes() {
    var texts = ConfirmKind.allCases.flatMap { [$0.title, $0.detail] } + ConfirmKind.Level.allCases.map(\.title) + TeachRule.Section.allCases.map(\.title)
    texts += SettingsFile.Part.allCases.filter { $0 != .ai }.flatMap { [$0.rawValue, $0.detail] } + SettingsFile.items.map(\.title)
    texts += ActionSpeed.allCases.map(\.rawValue) + SpeedTier.allCases.map(\.rawValue) + ReplyPreview.examples.map(\.title) + ActionPreview.State.allCases.map(\.rawValue) + Provider.allCases.map(\.needs)
    texts += [ScheduledTask.State.waiting, .acting, .following, .done, .expired, .failed, .stopped].map(\.label) + [Away.Reason.turnedOff, .opened, .closed, .touched, .locked, .slept, .lowBattery, .tooHot, .timeUp, .lostHold].map(\.text)
    texts += ["Ready", "Listening", "Thinking", "Waiting for you", "Review before I continue", "You're in control", "Something went wrong", "Say what to do."]
    for text in texts { #expect(Interface.translate(text, .zh) != text && Interface.translate(text, .en) == text, "\(text)") }
    #expect(Interface.translate("macOS stopped letting \(AppName.current) keep the Mac awake", .zh).contains(AppName.current))
}

extension SharedAgentTests {
    @MainActor @Test func theLanguageOfTheAppIsTheUsersChoice() {
        let settings = AppSettings.shared, standard = Language.standard
        defer { settings.interfaceLanguage = ""; Language.standard = standard }
        (PhoneLink.shared.origin, Session.shared.transcript) = (nil, [])   // another test's phone, or what was said last in one, would count more
        #expect(Interface.ofMac(["zh-Hans-US", "en"]) == .zh && Interface.ofMac(["en-US", "zh-Hans"]) == .en && Interface.ofMac(["fr"]) == .en && Interface.ofMac([]) == .en)
        #expect(settings.ownLanguage == .en && tr("Undo") == "Undo" && tr("every \("5 minutes")") == "every 5 minutes")
        settings.interfaceLanguage = "zh"
        Interface.apply()
        #expect(tr("Undo") == "撤销" && tr("\(3) waiting") == "3 个等待中" && Interface.time(90) == "1 小时 30 分钟")
        #expect(Interface.text("Reused an existing GitHub tab", with: "GitHub") == "已使用打开的 GitHub 标签页")
        #expect(Interface.rule(TeachRule(section: .say, when: "", wish: "简短")) == "始终：简短")
        // It is what counts where nothing tells, and only there.
        #expect(Language.of("27") == .zh && Language.of("👍") == .zh && Language.of("Open Notes") == .en && Language.of("打开备忘录") == .zh && TaskScheduler.shared.language == .zh)
        settings.interfaceLanguage = "en"
        Interface.apply()
        #expect(Language.of("27") == .en && Language.of("打开备忘录") == .zh)
    }

    @MainActor @Test func chineseIsAnsweredInChineseWithoutClaude() {
        let session = Session.shared, speaks = AppSettings.shared.speakReplies
        AppSettings.shared.speakReplies = false
        defer { AppSettings.shared.speakReplies = speaks; session.reply = nil; session.transcript = [] }
        session.finish("打开 Notes", "Opened Notes.")
        #expect(session.reply == "已打开 Notes.")
        session.finish("打开它", "Done.")
        #expect(session.reply == "好了。")
        session.finish("open Notes", "Opened Notes.")
        #expect(session.reply == "Opened Notes.")
    }
}
