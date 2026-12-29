import SwiftUI
import Speech
import Testing
@testable import Aurafall

@Test func englishNamesInChineseAreReadAsEnglish() async throws {
    func runs(_ text: String) -> [String] { MixedText.runs(of: text).map { ($0.isEnglish ? "en:" : "zh:") + $0.text } }
    #expect(runs("你的 GitHub 上有两个新的 pull request，Claude 还在跑测试。") == ["zh:你的", "en:GitHub", "zh:上有两个新的", "en:pull request", "zh:，", "en:Claude", "zh:还在跑测试。"])
    #expect(runs("Word 2 个，GPT5 也在 example.com 上") == ["en:Word", "zh:2 个，", "en:GPT5", "zh:也在", "en:example.com", "zh:上"])
    #expect(runs("今天很好。") == ["zh:今天很好。"] && runs("  ") == [])
    let sounds = try await MixedText.sounds(of: "打开 GitHub，Claude 在跑（API）。", mandarin: { "<\($0)>" }, english: { "[\($0)]" })
    #expect(sounds == "<打开> [GitHub], [Claude] <在跑（> [API]).")
}

@Test func aChineseReplyIsReadSentenceBySentence() {
    #expect(MixedText.pieces(of: "好的，打开了。要我告诉小王吗？") == ["好的，打开了。", "要我告诉小王吗？"])
    #expect(MixedText.pieces(of: "他说：“明天见！”然后走了。") == ["他说：“明天见！”", "然后走了。"])
    #expect(MixedText.pieces(of: "版本 2.5 在 example.com 上。真的？！") == ["版本 2.5 在 example.com 上。", "真的？！"])
    #expect(MixedText.pieces(of: "。。。") == [] && MixedText.pieces(of: "没有标点") == ["没有标点"])
    let long = String(repeating: "这句话很长很长，", count: 20), pieces = MixedText.pieces(of: long)
    #expect(pieces.count > 1 && pieces.joined() == long && pieces.allSatisfy { $0.count < 80 })
}

@MainActor @Test func theNaturalVoiceIsTheStandardForMandarin() {
    #expect(NaturalVoice.mandarinID(chosen: "") == "zf_001" && NaturalVoice.mandarinID(chosen: "zm_010") == "zm_010")
    #expect(NaturalVoice.mandarinID(chosen: "com.apple.voice.compact.zh-TW.Meijia") == nil)   // whoever chose one of the Mac's keeps it
    #expect(ChineseVoice.name(of: "") == "Female (natural)" && ChineseVoice.name(of: "nobody") == "nobody")
    #expect(NaturalVoice.mandarin.state == .idle)   // nothing is downloaded before somebody wants it
    #expect(Voice.wordsOrCharacters("好的，open Notes") == ["好", "的", "open", "notes"])
    // Its own reply, a little misheard, isn't somebody talking over it.
    var echo = TalkOver.Interruption()
    let reply = Voice.wordsOrCharacters("会议已经改到三点半了。")
    #expect(!echo.isReal(Voice.wordsOrCharacters("会议已经该到三点半"), over: reply, isStop: false, isSure: true) && !echo.isLikely())
}

/// The real voice: how soon it speaks, and whether both recognizers understand it. Downloads it if it is missing.
/// Apple's Chinese recognizer only takes part where macOS already has its model.
/// Opt-in: AURAFALL_E2E=1 [AURAFALL_SAMPLES=folder] swift test --filter e2eMandarinVoice
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eMandarinVoice() async throws {
    func megabytes() -> Int { var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }; return Int(i.phys_footprint / 1_000_000) }
    let clock = ContinuousClock(), before = megabytes(), settings = AppSettings.shared
    settings.understandChinese = true   // otherwise it is given up again right after loading, as nobody wants it
    defer { settings.understandChinese = false; NaturalVoice.updateMandarin() }
    print("ZH load \(await clock.measure { await NaturalVoice.mandarin.load() }), memory +\(megabytes() - before) MB")
    try #require(NaturalVoice.mandarin.state == .ready)
    let hearsChinese = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "zh-CN" }
    let texts = [("我给小王回了消息，把会议改到了三点半。", ["会议", "点半"], []), ("你的 GitHub 上有两个新的 pull request，Claude 还在跑测试，大概五分钟后完成。", ["上有两个", "测试", "分钟后完成"], ["github", "pullrequest"]),
                 ("好的，已经打开了。要不要我顺便把昨天的会议记录也发给他？", ["打开了", "会议记录"], []), ("Safari 和 Chrome 都更新到了最新版本，一共用了 2.5 GB。", ["更新", "最新版本"], ["safari", "chrome"])]
    for voice in NaturalVoice.mandarinVoices.map(\.id) {
        for (i, (text, chinese, english)) in texts.enumerated() {
            var sound: [Float] = [], first: Duration?
            let start = clock.now
            for try await part in NaturalVoice.mandarin.synthesize(text, voice: voice, speed: 1) { first = first ?? clock.now - start; sound += part }
            let took = clock.now - start, heard = Dictation.resample(try #require(ChineseSpeech.buffer(sound, rate: 24_000)))
            let zh = hearsChinese ? try await ChineseSpeech.recognize(heard).text : ""
            await Dictation.shared.load()
            let en = await Dictation.shared.transcribe(heard) ?? ""
            print("ZH \(voice) \(i + 1) first \(first!) all \(took) sound \(String(format: "%.1f", Double(sound.count) / 24_000)) s\n   \(text)\n   \(zh)\n   \(en)")
            if hearsChinese { #expect(chinese.allSatisfy { zh.replacingOccurrences(of: " ", with: "").contains($0) }, "\(zh)") }
            #expect(english.allSatisfy { (zh + " " + en).lowercased().replacingOccurrences(of: " ", with: "").contains($0) }, "\(zh) | \(en)")
            if let folder = ProcessInfo.processInfo.environment["AURAFALL_SAMPLES"] { try Wave.file(Wave.bytes(sound), rate: 24_000).write(to: URL(filePath: folder).appending(path: "new-\(voice)-\(i + 1).wav")) }
        }
    }
    print("ZH memory at the end +\(megabytes() - before) MB")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsTheChineseQuestion() async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: OnboardingView {}.environmentObject(AppSettings.shared).tint(Brand.coral))
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(500))
    let view = window.contentView!, picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: picture)
    try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!).appending(path: "onboarding.png"))
}
