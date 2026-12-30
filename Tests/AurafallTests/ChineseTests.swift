import AVFoundation
import Foundation
import Testing
@testable import Aurafall

@MainActor @Test func onlyAPlainChineseYesIsAYes() {
    for yes in ["是", "是的。", "好", "好的！", "可以", " 可 以 。", "确认", "同意", "继续", "发送。", "批准"] { #expect(PhoneLink.isYes(yes) && !PhoneLink.isNo(yes), "\(yes)") }
    for no in ["不", "不是", "不要！", "不行", "不可以", "不，可以", "取消。", "算了", "别发"] { #expect(PhoneLink.isNo(no) && !PhoneLink.isYes(no), "\(no)") }
    for other in ["不好的", "好像不对", "可以但是先改标题", "可以，但是先改标题", "可以 but", "好的好的，等一下", "是不是", "是的吗", "确认一下时间", "继续之前先等等", "发送给小王", "嗯", "哦", "可以1", "可以👍", "", "。"] {
        #expect(!PhoneLink.isYes(other) && !PhoneLink.isNo(other), "\(other)")
    }
    for stop in ["停", "停下。", "停止！", "停 一下"] { #expect(Voice.isStopCommand(stop) && !PhoneLink.isYes(stop), "\(stop)") }
    for other in ["停一下音乐", "不要停", "停车场在哪里", "别停", "暂停音乐", ""] { #expect(!Voice.isStopCommand(other), "\(other)") }
    #expect(ChineseSpeech.corrected("听一下。") == "停一下" && ChineseSpeech.corrected("听一下音乐") == "听一下音乐" && ChineseSpeech.corrected(" 打开 Safari。\n") == "打开 Safari。")
}

@Test func theLanguageIsTheOneTheTextIsIn() {
    for text in ["已打开 Safari。", "已打开 Google Chrome 和 Visual Studio Code。", "好", "已在 Terminal 里运行 npm test，12 个测试通过。", "816"] { #expect(Language.of(text, expecting: .zh) == .zh, "\(text)") }
    for text in ["Opened Safari.", "Done.", "The channel is called 设计 and has 3 new messages."] { #expect(Language.of(text, expecting: .zh) == .en, "\(text)") }
    for text in ["Opened Safari.", "I typed 你好 into Notes.", "816", ""] { #expect(Language.of(text) == .en, "\(text)") }
    for text in ["已打开 Safari。", "Claude: 所有测试都通过了。", "已打开 Google Chrome。", "VS Code 已打开。"] { #expect(Language.of(text) == .zh, "\(text)") }
    #expect(Language.zh.own("Opening Safari") == "正在打开 Safari" && Language.zh.own("Something new") == "Something new" && Language.en.own("Ready") == "Ready")
}

@MainActor @Test func longChineseRepliesEndWithASentence() {
    let sentence = "文件已经保存好了。"
    let short = PhoneLink.shortened(String(repeating: sentence, count: 60), to: 200)
    #expect(short == String(repeating: sentence, count: 22))   // 198 characters
    for end in ["！", "？"] { #expect(PhoneLink.shortened("好" + end + String(repeating: "啊", count: 300), to: 200) == "好" + end) }
}

@MainActor @Test func routinesAreCarefulInChinese() {
    func isSafe(_ request: String, typing text: String = "npm test\n") -> Bool {
        Routine(request: request, steps: [["tool": "open_app", "args": ["name": "Terminal"]], ["tool": "type_text", "args": ["text": text]]], say: "好了。").isSafe
    }
    #expect(isSafe("打开终端运行测试"))
    #expect(!isSafe("再运行一次测试") && !isSafe("把这个打开") && !isSafe("打开终端运行测试", typing: "删除所有文件"))
    #expect(Session.isComplaint("不对，是另一个") && !Session.isComplaint("打开不对称的图"))
}

/// Every sentence a phone can get as an error has a translation, also after someone rewords one.
@MainActor @Test func everyErrorIsTranslated() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Aurafall/PhoneLink.swift")
    let errors = try String(contentsOf: source, encoding: .utf8).matches(of: #/(?:refuse|\.error)\(\d+, "([^"]+)"\)/#).map { String($0.output.1) }
    #expect(errors.count > 20)
    for error in errors + [ChineseSpeech.mandarin].flatMap { [$0.isOff, $0.isDownloading, $0.hasFailed] } + [ChineseSpeech.didNotWork] { #expect(Chinese.sentences[error] != nil, "\(error)") }
    for tool in ["screenshot", "click", "type_text", "press_keys", "scroll", "annotate", "open_app", "window_action", "browser_read", "do_steps"] { #expect(Chinese.sentences[Agent.label(for: tool)] != nil, "\(tool)") }
}

/// A silent Claude that keeps what it was told.
@MainActor private func listeningClaude(_ file: URL) throws -> URL {
    let claude = FileManager.default.temporaryDirectory.appendingPathComponent("listening-claude-\(UUID().uuidString)")
    try "#!/bin/sh\nexec cat >> '\(file.path)'\n".write(to: claude, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    return claude
}

extension SharedAgentTests {
    @MainActor private func say(_ scene: PhoneScene, _ token: String, _ language: String?, text: String) async throws -> Answer {
        var headers = ["X-Request-ID": UUID().uuidString]
        headers["X-Language"] = language
        return try await scene.ask("POST", "/v1/say", token, headers, try JSONSerialization.data(withJSONObject: ["text": text]))
    }

    @MainActor @Test func recordingsAreHeardInTheirLanguage() async throws {
        let scene = try await PhoneScene(), link = scene.link, hearChinese = link.hearChinese, problem = link.chineseProblem
        defer { (link.hearChinese, link.chineseProblem) = (hearChinese, problem); scene.end() }
        let token = try scene.pair().token, wav = Wave.encode([0.1, 0.1], rate: 16_000)
        link.hear = { _ in "make a haiku" }
        link.hearChinese = { _ in "打开 Safari。" }
        link.chineseProblem = { nil }
        func record(_ language: String?) async throws -> Answer {
            var headers = ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"]
            headers["X-Language"] = language
            return try await scene.ask("POST", "/v1/say", token, headers, wav)
        }
        for (language, heard) in [("zh", "打开 Safari。"), ("ZH", "打开 Safari。"), ("en", "make a haiku"), (nil, "make a haiku"), ("fr", "make a haiku"), ("zh,en", "make a haiku")] {
            #expect(try await record(language).json["heard"] as? String == heard, "\(language ?? "none")")
        }
        // Not ready: says what to do, in Chinese, and only for Chinese.
        let before = scene.requests.count
        for why in [ChineseSpeech.mandarin.isOff, ChineseSpeech.mandarin.isDownloading, ChineseSpeech.mandarin.hasFailed] {
            link.chineseProblem = { why }
            let answer = try await record("zh")
            #expect(answer.status == 503 && answer.json["error"] as? String == Chinese.sentences[why])
        }
        #expect(scene.requests.count == before)
        #expect(try await record(nil).status == 200)
        link.chineseProblem = { nil }
        link.hearChinese = { _ in throw ToolError.failed("no model") }
        #expect(try await record("zh").json["error"] as? String == Chinese.sentences[ChineseSpeech.didNotWork])
        link.hearChinese = { _ in "" }
        #expect(try await record("zh").json["status"] as? String == "nothing")
        // Off is how it starts.
        #expect(!scene.settings.understandChinese && ChineseSpeech.shared.state == .off)
        #expect(await ChineseSpeech.shared.problem() == ChineseSpeech.mandarin.isOff)
    }

    @MainActor @Test func aChinesePhoneIsAnsweredInChinese() async throws {
        let scene = try await PhoneScene(voice: true), link = scene.link, voice = link.chineseVoice, silentClaude = scene.settings.claudePath
        let told = FileManager.default.temporaryDirectory.appendingPathComponent("told-\(UUID().uuidString)"), claude = try listeningClaude(told)
        scene.settings.claudePath = claude.path
        defer { link.chineseVoice = voice; scene.settings.claudePath = silentClaude; scene.end(); [told, claude].forEach { try? FileManager.default.removeItem(at: $0) } }
        link.chineseVoice = { { $1([Float](repeating: 0.1, count: 1000 + $0.count)) } }
        let phone = try scene.pair(), other = try scene.pair("Other")
        func state(_ token: String) async throws -> [String: Any] { try await scene.ask("GET", "/v1/state", token).json }
        func shown(_ key: String) async throws -> String? { try await state(phone.token)[key] as? String }
        func notes() -> Int { ((try? String(contentsOf: told, encoding: .utf8)) ?? "").components(separatedBy: "The user speaks Chinese").count - 1 }
        #expect(try await shown("label") == "Ready")
        #expect(try await state(phone.token)["lang"] is NSNull)

        #expect(try await say(scene, phone.token, "zh", text: "写一首关于雨的诗").json["heard"] as? String == "写一首关于雨的诗")
        #expect(await AppControl.waitUntil(5) { notes() == 1 })
        #expect(try await shown("label") == "正在思考")
        scene.claudeReplies("已在 Notes 里写好了。")
        let mine = try await state(phone.token), theirs = try await state(other.token)
        #expect(mine["lang"] as? String == "zh")
        #expect(mine["reply"] as? String == "已在 Notes 里写好了。")
        #expect(mine["label"] as? String == "就绪")
        #expect(theirs["lang"] is NSNull && theirs["reply"] is NSNull)
        #expect(theirs["label"] as? String == "Ready")
        let id = try #require(mine["speech"] as? String), sound = try await scene.ask("GET", "/v1/speech/\(id)", phone.token), size = 44 + 2 * (1000 + "已在 Notes 里写好了。".count)
        #expect(sound.body.count == size)   // the Chinese voice read it

        // Whatever Claude really says counts, and without a Chinese voice the phone reads it, never an English voice.
        _ = try await say(scene, phone.token, "zh", text: "写一首诗")
        scene.claudeReplies("Here it is.")
        #expect(try await shown("lang") == "en")
        #expect(try await shown("speech") != nil)
        link.chineseVoice = { nil }
        _ = try await say(scene, phone.token, "zh", text: "写一首诗")
        scene.claudeReplies("写好了。")
        #expect(try await shown("lang") == "zh")
        #expect(try await state(phone.token)["speech"] is NSNull)

        // Questions, and errors about something else. The language is kept with the phone.
        let asked = Task { await scene.session.ask("要哪一个文件？") }
        #expect(await AppControl.waitUntil(3) { scene.session.phase == .asking("要哪一个文件？") })
        #expect(try await shown("lang") == "zh")
        _ = try await say(scene, phone.token, "zh", text: "第二个")
        #expect(await asked.value == "第二个")
        #expect(try await scene.ask("GET", "/v1/speech/x", phone.token).json["error"] as? String == "这条回复已经不在了。")
        #expect(PairedPhones().language(of: phone.id) == .zh)

        // English again as soon as it says so, or says nothing, and always at the Mac.
        #expect(await AppControl.waitUntil(5) { notes() == 3 })
        _ = try await say(scene, phone.token, nil, text: "make a haiku")
        #expect(try await shown("label") == "Thinking")
        scene.claudeReplies("Done.")
        #expect(try await shown("lang") == "en")
        _ = try await say(scene, phone.token, "zh", text: "写一首诗")
        #expect(await AppControl.waitUntil(5) { notes() == 4 })
        scene.session.submit("make a limerick")
        try await Task.sleep(for: .milliseconds(500))
        #expect(notes() == 4)
    }

    /// The same promise as in English: nothing goes ahead without a clear yes.
    @MainActor @Test func aChineseRequestNeedsAYes() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), session = scene.session
        func begin(_ language: String = "zh") async throws -> Task<Bool, Never> {
            _ = try await say(scene, phone.token, language, text: "告诉小王我晚到")
            let answer = Task { await session.confirm("把这条消息发给小王", seconds: 0.2) }
            #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
            return answer
        }
        var answer = try await begin()
        let state = try await scene.ask("GET", "/v1/state", phone.token).json
        #expect(state["lang"] as? String == "zh")
        #expect(state["reply"] as? String == "要继续吗？请回答“可以”或“取消”。 把这条消息发给小王")
        #expect(state["label"] as? String == "等你回答")
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.confirmID != nil)   // the Mac's own countdown would be over
        #expect(try await say(scene, phone.token, "zh", text: "可以。").status == 200)
        #expect(await answer.value)

        for (said, isRequest) in [("不可以", false), ("取消", false), ("不好的", false), ("好像不对", false), ("可以，但是先改标题", true)] {
            answer = try await begin()
            let before = scene.requests.count
            #expect(try await say(scene, phone.token, "zh", text: said).status == 200)
            #expect(await !answer.value, "\(said)")
            let added = scene.requests.count - before
            #expect(added == (isRequest ? 1 : 0), "\(said)")
        }
        // By voice, what noise can sound like isn't an answer. The Mac keeps waiting.
        let hearChinese = scene.link.hearChinese, problem = scene.link.chineseProblem
        defer { (scene.link.hearChinese, scene.link.chineseProblem) = (hearChinese, problem) }
        scene.link.chineseProblem = { nil }
        func speak(_ heard: String) async throws -> String? {
            scene.link.hearChinese = { _ in heard }
            return try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "X-Language": "zh", "Content-Type": "audio/wav"], Wave.encode([0.1, 0.1], rate: 16_000)).json["status"] as? String
        }
        answer = try await begin()
        for noise in ["是", "好。"] { #expect(try await speak(noise) == "nothing" && session.confirmID != nil) }
        #expect(try await speak("好的") == "accepted")
        #expect(await answer.value)
        answer = try await begin()
        #expect(try await say(scene, phone.token, "zh", text: "好").status == 200)   // typed
        #expect(await answer.value)
        // "停" ends everything, whatever language the phone says it is in.
        for language in ["zh", "en"] {
            answer = try await begin(language)
            #expect(try await say(scene, phone.token, language, text: "停").json["status"] as? String == "stopped")
            #expect(await !answer.value && session.phase == .idle)
        }
        // Nobody answers, and the phone has changed language meanwhile.
        PhoneLink.confirmSeconds = 0.4
        for language in ["zh", "en"] {
            answer = try await begin(language)
            scene.link.phones.noteLanguage(language == "zh" ? .en : .zh, of: phone.id)
            #expect(await !answer.value)
        }
    }

    /// Once the phone is gone its request counts as the Mac's, where "yes" is only a matter of seconds. So the work has to end with it, also while Claude checks what it did.
    @MainActor @Test func nothingGoesAheadAfterThePhoneIsGone() async throws {
        let scene = try await PhoneScene(), session = scene.session, agent = scene.agent
        defer { scene.end() }
        for (isChecking, isRemoved) in [(false, false), (true, false), (false, true), (true, true)] {
            if !scene.link.server.isRunning { try await scene.link.open(port: 0) }
            let phone = try scene.pair()
            _ = try await say(scene, phone.token, "zh", text: "告诉小王我晚到")
            if isChecking { _ = agent.tell("已经发了。") }
            #expect(agent.isChecking == isChecking && session.isWorking == !isChecking)
            let turn = agent.turn
            if isRemoved { scene.link.remove(phone.id) } else { scene.link.close() }
            #expect(agent.turn != turn && !agent.isChecking && session.phase == .idle && scene.link.origin == nil, "checking: \(isChecking), removed: \(isRemoved)")
        }
    }

    /// The Mac's own Chinese voice, as the phone gets it.
    @MainActor @Test(.enabled(if: !ChineseVoice.voices().isEmpty)) func theMandarinVoiceCanBeChosen() async throws {
        let settings = AppSettings.shared, voices = ChineseVoice.voices(), before = settings.mandarinVoiceID
        defer { settings.mandarinVoiceID = before }
        #expect(voices.allSatisfy { ["zh-CN", "zh-TW"].contains($0.language) } && Set(voices.map(ChineseVoice.label)).count == voices.count)   // no Cantonese, and none twice
        settings.mandarinVoiceID = ""
        #expect(ChineseVoice.macVoice == voices[0])
        settings.mandarinVoiceID = voices.last!.identifier
        #expect(ChineseVoice.macVoice == voices.last)
        settings.mandarinVoiceID = "com.example.deleted"
        #expect(ChineseVoice.macVoice == voices[0])
    }

    @MainActor @Test(.enabled(if: !ChineseVoice.voices().isEmpty)) func theMacsChineseVoiceSpeaks() async throws {
        let read = try #require(ChineseVoice.reader()), samples = try await read("已经在 Safari 里打开了。要我告诉小王吗？")
        #expect(samples.count > ChineseVoice.rate && samples.contains { abs($0) > 0.1 })
    }

    @MainActor @Test(.enabled(if: !ChineseVoice.voices().isEmpty)) func aNewMandarinVoiceIsUsedWithoutARestart() {
        let settings = AppSettings.shared, before = settings.mandarinVoiceID
        defer { settings.mandarinVoiceID = before; ChineseVoice.known = nil }
        settings.mandarinVoiceID = ""
        _ = ChineseVoice.macVoice
        ChineseVoice.known = []   // as if there was none when it first looked
        #expect(ChineseVoice.macVoice == nil)
        NotificationCenter.default.post(name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
        #expect(ChineseVoice.macVoice == ChineseVoice.voices()[0])
    }

    /// They share one speech engine, so a line must not cut off, or end up in, another.
    @MainActor @Test(.enabled(if: !ChineseVoice.voices().isEmpty)) func mandarinLinesDontMixUp() async throws {
        let read = try #require(ChineseVoice.reader()), short = "好的。", long = "我给小王回了消息，把会议改到了三点半，还订了一张去上海的火车票。"
        let one = Task { try await read(long) }
        #expect(await AppControl.waitUntil(5) { ChineseVoice.line != nil })
        let second = try await read(short), first = try await one.value   // the second while the engine is busy
        #expect(first.count > second.count * 2, "\(first.count) and \(second.count)")

        let givenUp = Task { try await read(long) }
        try await Task.sleep(for: .milliseconds(5))
        givenUp.cancel()
        let after = try await read(short)
        #expect(abs(after.count - second.count) < ChineseVoice.rate / 2, "\(after.count) and \(second.count)")

        let deadline = ContinuousClock.now + .seconds(20)
        while ChineseVoice.line != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ChineseVoice.line == nil)   // free again, also after a line nobody waited for
        for _ in 1...2 {
            let again = try await read(long)
            #expect(abs(again.count - first.count) < ChineseVoice.rate / 2, "\(again.count) and \(first.count)")
        }
    }
}

/// Real recognition of a real voice, both ways. Needs the model from Settings › Phone › Understand Chinese; downloads it if it is missing.
/// Opt-in: AURAFALL_CHINESE=1 swift test --filter chineseSpeechIsUnderstood
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_CHINESE"] == "1"))
func chineseSpeechIsUnderstood() async throws {
    let settings = AppSettings.shared, speech = ChineseSpeech.shared
    settings.understandChinese = true
    speech.applySetting()
    defer { settings.understandChinese = false; speech.applySetting() }
    #expect(await AppControl.waitUntil(50) { speech.state == .ready })
    #expect(await speech.problem() == nil)
    let sentences: [(say: String, words: [String])] = [
        ("打开计算器，算一下四十八乘以十七", ["打开计算器", "48", "17"]), ("给小王发一封邮件，说我晚到十分钟", ["小王", "邮件", "晚到"]), ("帮我把这个文件重命名为会议记录", ["重命名", "会议记录"]),
        ("打开 Safari", ["打开"]), ("打开 Chrome，搜索明天北京的天气", ["打开", "搜索明天北京的天气"]), ("把音量调小一点", ["音量", "调小一点"]),
        ("可以，但是先改标题", ["可以", "但是先改标题"]), ("好像不对", ["好像不对"]), ("不好的", ["不好的"]),
    ]
    for (say, words) in sentences {
        let start = Date(), heard = try await ChineseSpeech.transcribe(try spoken(say, by: "Tingting"))
        print("CHINESE", say, "→", heard, String(format: "%.2f s", Date().timeIntervalSince(start)))
        #expect(words.allSatisfy { heard.replacingOccurrences(of: " ", with: "").contains($0) }, "\(heard)")
        #expect(!PhoneLink.isYes(heard))
    }
    for (group, check) in [(["是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准"], PhoneLink.isYes), (["不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发"], PhoneLink.isNo),
                           (["停", "停下", "停止", "停一下"], Voice.isStopCommand)] as [([String], (String) -> Bool)] {
        for word in group {
            let heard = try await ChineseSpeech.transcribe(try spoken(word, by: "Tingting"))
            print("CHINESE", word, "→", heard)
            #expect(check(heard), "\(word) was heard as \(heard)")
        }
    }
    #expect(try await ChineseSpeech.transcribe([Float](repeating: 0, count: 32_000)).isEmpty)
    // What the phone would play, heard again.
    let read = try #require(ChineseVoice.reader()), sound = try #require(ChineseSpeech.buffer(try await read("会议已经改到四点了。"), rate: Double(ChineseVoice.rate)))
    #expect(try await ChineseSpeech.transcribe(Dictation.resample(sound)).contains("会议已经改到"))
}

extension SharedAgentTests {
    /// What came with "Only my voice" and "Teach it" may neither pass for an answer nor swallow one.
    @MainActor @Test func commentsAndStrangersDontAnswer() async throws {
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, hearChinese = link.hearChinese, problem = link.chineseProblem
        defer { (link.hearChinese, link.chineseProblem) = (hearChinese, problem); Teaching.shared.forgetAll(); scene.end() }
        link.chineseProblem = { nil }
        let token = try scene.pair().token
        func speak(_ said: String, _ language: String, _ who: VoiceCheck.Verdict) async throws -> String? {
            (link.hear, link.hearChinese, link.words) = ({ _ in said }, { _ in said }, { (try await $1($0), who) })
            let headers = ["X-Request-ID": UUID().uuidString, "X-Language": language, "Content-Type": "audio/wav"]
            return try await scene.ask("POST", "/v1/say", token, headers, Wave.encode([0.1, 0.1], rate: 16_000)).json["status"] as? String
        }
        for (language, ask, comments, yes, no, stop) in [("en", "tell Sam I'm late", ["too long", "next time just say done"], "yes", "no", "stop"), ("zh", "告诉小王我晚到", ["太长了。", "以后说短一点"], "可以", "不要", "停")] {
            func begin() async throws -> Task<Bool, Never> {
                #expect(try await speak(ask, language, .owner) == "accepted")
                let answer = Task { await session.confirm("Send it", seconds: 0.1) }
                #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
                return answer
            }
            // A comment is kept, the question stays, and it can still be answered.
            var answer = try await begin()
            let requests = scene.requests.count
            for comment in comments {
                #expect(try await speak(comment, language, .owner) == "accepted")
                #expect(session.confirmID != nil && Teaching.shared.corrections.last?.comment == comment, "\(comment)")
            }
            #expect(scene.requests.count == requests)
            #expect(try await speak(yes, language, .owner) == "accepted")
            #expect(await answer.value)
            // Someone else can't say yes or ask for anything, but can say no and stop.
            answer = try await begin()
            #expect(try await speak(yes, language, .someoneElse) == "notYou" && session.confirmID != nil)
            #expect(try await speak(ask, language, .someoneElse) == "notYou" && session.confirmID != nil)
            #expect(try await speak(no, language, .someoneElse) == "accepted")
            #expect(await !answer.value)
            answer = try await begin()
            #expect(try await speak(stop, language, .someoneElse) == "stopped")
            #expect(await !answer.value)
            #expect(try await speak(no, language, .someoneElse) == "notYou")   // nothing waits for it
        }
        for request in ["下次告诉我他几点来", "以后请说中文", "太长的文件都删掉", "写短一点"] { #expect(!Teaching.isCorrection(request), "\(request)") }
    }

    /// A copy built under another name says so to its phones, and its pairing page opens the app of that name.
    @MainActor @Test func aCopyGoesByItsOwnName() async throws {
        let scene = try await PhoneScene()
        defer { AppName.current = "Aurafall"; scene.end() }
        let token = try scene.pair().token
        func page(_ path: String) async throws -> String { String(decoding: try await scene.ask("GET", path).body, as: UTF8.self) }
        func refusal(_ language: String) async throws -> String { try await scene.ask("POST", "/v1/stop", token, ["X-Aurafall": "", "X-Language": language]).json["error"] as? String ?? "" }
        #expect(try await page("/app.js").contains("`aurafall://pair?host="))
        #expect(try await refusal("en") == "Only Aurafall's own app can do this.")
        AppName.current = "My Jarvis"
        let app = try await page("/app.js"), link = try await page("/link.js"), index = try await page("/")
        #expect(app.contains("`myjarvis://pair?host=") && app.contains("the My Jarvis app") && !app.contains("aurafall://"))
        #expect(link.contains("\"X-Aurafall\": \"1\"") && link.contains("but My Jarvis isn’t open there"))
        #expect(index.contains("open My Jarvis’s Settings") && !index.contains("Aurafall"))
        #expect(try await refusal("en") == "Only My Jarvis's own app can do this.")
        #expect(try await refusal("zh") == "只有 My Jarvis 自己的 App 可以这样做。")
    }
}
