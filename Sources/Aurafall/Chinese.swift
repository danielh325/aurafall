import Foundation

/// The languages a phone can be used in. Everything here only matters once a phone says `X-Language: zh`.
enum Language: String, Codable {
    case en, zh

    /// What `text` is really written in. App names stay as they are in Chinese and a Chinese name can be part of an English sentence, so it helps to know what to expect.
    static func of(_ text: String, expecting expected: Language = .en) -> Language {
        let han = text.unicodeScalars.count { $0.properties.isIdeographic }, words = text.matches(of: #/[A-Za-z][A-Za-z'’]*/#).map(\.output)
        if han == 0 { return words.isEmpty ? expected : .en }
        return expected == .zh ? words.count { $0.first!.isLowercase } > han ? .en : .zh : han > 2 * words.count ? .zh : .en
    }

    /// One of Aurafall's own sentences in this language, or as it is if there is no translation.
    func own(_ english: String) -> String {
        let known = Chinese.sentences[english] ?? Chinese.sentences[english.replacingOccurrences(of: AppName.current, with: AppName.original)]
        guard self == .zh else { return known == nil ? english : AppName.put(in: english) }
        if let known { return AppName.put(in: known) }
        return Chinese.beginnings.first { english.hasPrefix($0.key) }.map { $0.value + english.dropFirst($0.key.count) } ?? english
    }
}

/// What this copy is called: Aurafall, unless scripts/bundle.sh was told another name.
enum AppName {
    static let original = "Aurafall"
    nonisolated(unsafe) static var current = Bundle.main.bundleIdentifier == nil ? original : Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? original   // tests change it
    static var isRenamed: Bool { current != original }
    /// The start of links that open the phone app of the same name.
    static var scheme: String { current.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    static func put(in text: String) -> String { !isRenamed ? text : text.replacing(#/(X-)?Aurafall/#) { $0.output.1 == nil ? current : String($0.output.0) } }
}

enum Chinese {
    static let noteForClaude = "[The user speaks Chinese. For this request, write everything they will see or hear in Simplified Chinese: your replies, say, questions and what confirm_action describes. "
        + "Names of apps and files stay as they are, and so does text they want in another language.]"

    // MARK: Yes, no and stop

    private static let yes: Set<String> = ["是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准"]
    private static let no: Set<String> = ["不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发"]
    private static let stop: Set<String> = ["停", "停下", "停止", "停一下"]

    static func isYes(_ text: String) -> Bool { yes.contains(bare(text)) }
    static func isNo(_ text: String) -> Bool { no.contains(bare(text)) }
    static func isStop(_ text: String) -> Bool { stop.contains(bare(text)) }
    /// In 3400 tries with clicks, hisses, hums and coughs, "是" was heard 8 times and "好" once. So by voice they don't count as a yes; typed they do.
    static func canBeNoise(_ text: String) -> Bool { ["是", "好"].contains(bare(text)) }
    /// Only punctuation and spaces are left out, so with anything else in it a text is never just a yes.
    private static func bare(_ text: String) -> String { text.filter { !$0.isPunctuation && !$0.isWhitespace } }

    // MARK: Aurafall's own words on a phone

    static let beginnings = ["Opening ": "正在打开 ", "Claude stopped: ": "Claude 已停止："]
    static let sentences = [
        // What the Mac is doing
        "Ready": "就绪", "Your Mac is locked": "Mac 已锁定", "Thinking": "正在思考", "Working": "正在处理", "Looking": "正在查看", "Reconnecting": "正在重新连接",
        "Clicking": "正在点击", "Double-clicking": "正在双击", "Dragging": "正在拖动", "Scrolling": "正在滚动", "Typing": "正在输入", "Pressing keys": "正在按键",
        "Opening": "正在打开", "Opening page": "正在打开网页", "Browsing": "正在浏览网页", "Searching": "正在搜索", "Showing you": "正在为你标出", "Arranging windows": "正在排列窗口",
        "Switching window": "正在切换窗口", "Quitting app": "正在退出 App", "Running script": "正在运行脚本", "Starting agents": "正在启动后台任务",
        "Waiting for agents": "正在等待后台任务", "Asking Sentient": "正在询问 Sentient", "Continuing": "继续进行", "Something went wrong": "出错了", "Turning on away mode": "正在开启离开模式", "Turning off away mode": "正在关闭离开模式",
        "Waiting for you": "等你回答", "Waiting for an answer at the Mac": "正在 Mac 上等待回答", "Paused while someone uses your Mac": "有人在使用 Mac，已暂停",
        "Should I go ahead?": "要继续吗？请回答“可以”或“取消”。", "Okay, I didn't do it.": "好的，没有执行。",
        // What went wrong
        "Couldn't start Claude Code. Check Settings › General › Claude CLI path.": "无法启动 Claude Code。请在 Mac 上检查 Settings › General › Claude CLI path。",
        "Something went wrong.": "出错了。",
        "I can't reach Claude. Check your internet connection, then ask again.": "无法连接 Claude。请检查 Mac 的网络，然后再说一次。",
        "Part of the phone app is missing. Install Aurafall again on your Mac.": "手机页面缺少文件。请在 Mac 上重新安装 Aurafall。",
        "Away mode is on. Close the lid when you go. Your Mac stays unlocked for Aurafall until someone touches it.": "离开模式已开启。离开时请合上盖子。在有人碰它之前，Mac 会一直为 Aurafall 保持解锁。",
        "Away mode is off.": "离开模式已关闭。",
        // About how it tells things
        "You're welcome.": "不客气。", "Okay, forgotten.": "好的，已经忘掉了。",
        "Got it.": "知道了。", "Got it. I'm still waiting for a yes or a no.": "知道了。我还在等你回答“可以”或“取消”。",
        "This phone isn't paired with this Mac any more.": "这部手机已不再与这台 Mac 配对。",
        "This address doesn't belong to this Mac.": "这个地址不属于这台 Mac。",
        "Another site can't use this Mac.": "其他网站不能使用这台 Mac。",
        "This Mac can't be used from the open internet.": "不能从公开的互联网使用这台 Mac。",
        "There is nothing here.": "这里什么也没有。",
        "That can't be done here.": "这里不能这样做。",
        "Only Aurafall's own app can do this.": "只有 Aurafall 自己的 App 可以这样做。",
        "The code is missing.": "缺少配对码。",
        "That code is wrong or too old. Make a new one on your Mac: Aurafall › Settings › Phone.": "配对码错误或已过期。请在 Mac 上重新生成：Aurafall › Settings › Phone。",
        "Too many wrong codes. Make a new one on your Mac: Aurafall › Settings › Phone.": "输错的次数太多。请在 Mac 上重新生成配对码：Aurafall › Settings › Phone。",
        "The request has no number.": "请求缺少编号。",
        "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.": "无法使用这段录音。它必须是 16 kHz、单声道、16 位的 WAV 文件，最长一分钟。",
        "Your Mac is still getting ready to understand speech. Try again in a minute, or type.": "Mac 还在准备语音识别。请过一分钟再试，或者打字。",
        "That text is missing or too long.": "没有文字，或者文字太长。",
        "Only speech or text can be sent.": "只能发送语音或文字。",
        "The answer is missing.": "缺少回答。",
        "This isn't waiting for an answer any more.": "这件事已经不再等待回答。",
        "Your Mac couldn't take a picture of its screen.": "Mac 无法截取屏幕。",
        "Your Mac couldn't take a picture of its screen. It may be locked or asleep.": "Mac 无法截取屏幕，可能已锁定或正在睡眠。",
        "Aurafall isn't allowed to see the screen yet. On your Mac, turn on Screen Recording for it in System Settings.": "Aurafall 还没有查看屏幕的权限。请在 Mac 的系统设置中为它打开“屏幕录制”。",
        "Somebody at your Mac ended this.": "有人在 Mac 上结束了观看。",
        "That reply is gone.": "这条回复已经不在了。",
        ChineseSpeech.isOff: "这台 Mac 还没有开启中文识别。请在 Mac 上打开 Aurafall › Settings › Phone，开启“Understand Chinese”，或者打字。",
        ChineseSpeech.isDownloading: "Mac 正在下载中文识别模型。请过一分钟再试，或者打字。",
        ChineseSpeech.hasFailed: "Mac 没能下载中文识别模型。请在 Mac 上打开 Aurafall › Settings › Phone，点击“Try again”，或者打字。",
        ChineseSpeech.didNotWork: "Mac 没能识别这段录音。请再说一遍，或者打字。",
    ]
}
