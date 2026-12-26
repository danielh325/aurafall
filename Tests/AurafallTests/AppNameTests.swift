import Foundation
import Testing
@testable import Aurafall

/// Everything a user reads uses the name this copy was built with, so no text may have the original one fixed in it.
@Test func noTextHasAFixedName() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardizedFileURL, sources = repo.appendingPathComponent("Sources/Aurafall")
    /// Not shown, or named on the way out by `AppName.put` or `Language.own` (which `aCopyGoesByItsOwnName` and `everyErrorIsTranslated` check).
    let allowed: [(file: String, text: String)] = [
        ("", "NSLog("), ("", "AppName.put(in:"), ("PhoneLink.swift", ".error("), ("PhoneLink.swift", "refuse("), ("PhoneServer.swift", ".error(500"),
        ("Chinese.swift", "\": \""), ("Chinese.swift", "ChineseSpeech."), ("Chinese.swift", "static let original"), ("Chinese.swift", "X-)?"), ("ChineseSpeech.swift", "nonisolated static let"),
        ("Agent.swift", "You are Aurafall, a computer-use assistant"), ("Agent.swift", "Aurafall then repeats them at once"),   // the instructions, see below
        ("Agent.swift", ".record("), ("Session.swift", ".record("), ("Agent.swift", "hasPrefix("), ("Agent.swift", "appendingPathComponent(\"Aurafall\")"),   // stored
        ("SettingsView.swift", "Based on Aurafall by Eunchan (Daniel) Hwang, MIT License"),
    ]
    var checked = 0
    for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
        for (n, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
            let code = line.replacing(#/(^|\s)\/\/.*$/#, with: "")
            checked += 1
            guard code.contains(#/\bAurafall\b/#), !allowed.contains(where: { ($0.file.isEmpty || $0.file == file.lastPathComponent) && code.contains($0.text) }) else { continue }
            Issue.record("\(file.lastPathComponent):\(n + 1) has a fixed name: \(code.trimmingCharacters(in: .whitespaces))")
        }
    }
    #expect(checked > 3000)
    // What macOS shows comes from Info.plist, where only the program inside keeps its name.
    let plist = try String(contentsOf: repo.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8).components(separatedBy: "\n").filter { $0.contains("<string>") && $0.contains("Aurafall") }
    #expect(plist == ["  <key>CFBundleExecutable</key><string>Aurafall</string>"])
}

extension SharedAgentTests {
    @MainActor @Test func theOriginalKeepsItsTexts() {
        #expect(AppName.current == "Aurafall" && !AppName.isRenamed)
        #expect(DropPermission.screen.service == "ScreenCapture" && Agent.named("Aurafall: Done.") == "Aurafall: Done.")
        #expect(AppName.put(in: Agent.systemPrompt) == Agent.systemPrompt)
        #expect(Away.Reason.lostHold.text == "macOS stopped letting Aurafall keep the Mac awake")
        defer { AppName.current = AppName.original }
        AppName.current = "Jarvis"
        #expect(Away.Reason.lostHold.text == "macOS stopped letting Jarvis keep the Mac awake")
        #expect(Agent.named("Aurafall: Done.") == "Jarvis: Done." && Agent.named("User: open Aurafall") == "User: open Aurafall")
        let prompt = AppName.put(in: Agent.systemPrompt)
        #expect(prompt.hasPrefix("You are Jarvis, a computer-use assistant") && !prompt.contains("Aurafall"))
        // A sentence that already has the new name is still translated.
        #expect(Language.zh.own("Away mode is on. Close the lid when you go. Your Mac stays unlocked for Jarvis until someone touches it.").hasPrefix("离开模式已开启"))
    }
}
