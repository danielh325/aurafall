import Foundation

/// The languages Jarvis uses for phone requests and replies.
enum Language: String, Codable {
    case en, zh

    /// Existing paired phones may still carry the old language code.
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        let code = try value.decode(String.self)
        guard let language = Self.requested(code) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown phone language")
        }
        self = language
    }

    static func requested(_ code: String) -> Language? {
        code == "yue" ? .zh : Language(rawValue: code)
    }

    var isChinese: Bool { self != .en }
    /// What Claude is told with a request in this language.
    var noteForClaude: String? { isChinese ? Chinese.noteForClaude : nil }

    /// Where nothing tells, such as for a number or an alert: the language the user chose for the app. Kept here, as this is asked from everywhere.
    nonisolated(unsafe) static var standard = Language.en

    /// What `text` is really written in. App names stay as they are in Chinese and a Chinese name can be part of an English sentence, so it helps to know what to expect.
    static func of(_ text: String, expecting expected: Language? = nil) -> Language {
        let han = text.unicodeScalars.count { $0.properties.isIdeographic }, words = text.matches(of: #/[A-Za-z][A-Za-z'’]*/#).map(\.output)
        let given = expected, expected = expected ?? (looksChinese(text) ? .zh : .en)
        if han == 0 { return words.isEmpty ? given ?? standard : .en }
        return expected.isChinese ? words.count { $0.first!.isLowercase } > han ? .en : expected : han > 2 * words.count ? .zh : .en
    }

    /// It begins or ends like Chinese, however many app names are in it: "已打开 Google Chrome。", "VS Code 已打开。"
    private static func looksChinese(_ text: String) -> Bool {
        text.last { !$0.isWhitespace }.map { "。！？".contains($0) } == true || text.first(where: \.isLetter)?.unicodeScalars.contains { $0.properties.isIdeographic } == true
    }

    /// One of Aurafall's own sentences in this language, or as it is if there is no translation.
    func own(_ english: String) -> String {
        let original = english.replacingOccurrences(of: AppName.current, with: AppName.original)
        let known = Chinese.sentences[english] ?? Chinese.sentences[original]
        guard isChinese else { return known == nil ? english : AppName.put(in: english) }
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
    static let noteForClaude = "[The user speaks Chinese. For this request, use standard Mandarin and write everything they will see or hear in Simplified Chinese: your replies, say, questions and what confirm_action describes. "
        + "Names of apps and files stay as they are, and so does text they want in another language.]"

    // MARK: Yes, no and stop

    private static let yes: Set<String> = ["是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准", "好呀", "好啊", "好啦", "可以呀", "可以啊", "確認", "繼續", "發送"]
    private static let no: Set<String> = ["不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "別發"]
    private static let stop: Set<String> = ["停", "停下", "停止", "停一下", "停手", "停一停"]

    static func isYes(_ text: String) -> Bool { yes.contains(bare(text)) }
    static func isNo(_ text: String) -> Bool { no.contains(bare(text)) }
    static func isStop(_ text: String) -> Bool { stop.contains(bare(text)) }
    /// In 3400 tries with clicks, hisses, hums and coughs, "是" was heard 8 times and "好" once. So by voice they don't count as a yes; typed they do.
    static func canBeNoise(_ text: String) -> Bool { ["是", "好"].contains(bare(text)) }
    /// Only punctuation and spaces are left out, so with anything else in it a text is never just a yes.
    /// "Bye" in Mandarin, perhaps with the name (its letters, or as Chinese speakers write Jarvis).
    static func isGoodbye(_ text: String, to name: String = "jarvis") -> Bool {
        let said = bare(text).lowercased().replacingOccurrences(of: name, with: "").replacing(#/[贾加佳家嘉賈][维威維]斯/#, with: "")
        return goodbye.contains(said)
    }
    private static let goodbye: Set<String> = Set(["拜拜", "再见", "再見"].flatMap { bye in
        ["", "好", "好的", "好啦", "谢谢", "谢谢你", "多谢", "行"].flatMap { first in ["", "啦", "了", "咯", "啊"].map { first + bye + $0 } }
    })

    private static func bare(_ text: String) -> String { text.filter { !$0.isPunctuation && !$0.isWhitespace } }

    // MARK: Aurafall's own words on a phone

    static let beginnings = ["Opening ": "正在打开 ", "Opened ": "已打开 ", "Claude stopped: ": "Claude 已停止："]
    static let sentences = [
        "The alert has no number.": "这条提醒缺少编号。",
        "Hands-free listening has been removed. Update Jarvis on your phone and press Talk.": "已移除免按键唤醒。请更新手机上的 Jarvis，然后按讲话按钮。",
        // What the Mac is doing
        "Ready": "就绪", "Your Mac is locked": "Mac 已锁定", "Thinking": "正在思考", "Working": "正在处理", "Starting your task": "正在开始你的任务", "Looking": "正在查看", "Reconnecting": "正在重新连接",
        "Clicking": "正在点击", "Double-clicking": "正在双击", "Dragging": "正在拖动", "Scrolling": "正在滚动", "Typing": "正在输入", "Pressing keys": "正在按键",
        "Opening": "正在打开", "Opening page": "正在打开网页", "Browsing": "正在浏览网页", "Searching": "正在搜索", "Showing you": "正在为你标出", "Arranging windows": "正在排列窗口",
        "Switching window": "正在切换窗口", "Quitting app": "正在退出 App", "Running script": "正在运行脚本", "Starting agents": "正在启动后台任务",
        "Waiting for agents": "正在等待后台任务", "Asking Sentient": "正在询问 Sentient", "Continuing": "继续进行", "Something went wrong": "出错了",  "Keeping your Mac awake": "正在让 Mac 保持唤醒", "Letting your Mac sleep": "正在恢复正常睡眠",
        "Waiting for you": "等你回答", "Waiting for an answer at the Mac": "正在 Mac 上等待回答", "Paused while someone uses your Mac": "有人在使用 Mac，已暂停",
        "Should I go ahead?": "要继续吗？请回答“可以”或“取消”。", TaskScheduler.unclear: "请回答“可以”或“取消”。", "Okay, I didn't do it.": "好的，没有执行。",
        // Unlocking
        "Unlocking": "正在解锁", Unlock.done: "Mac 已解锁。",
        Unlock.notSetUp: "还不能解锁 Mac。请先在 Mac 上打开 Settings › My voice，保存它的密码。",
        Unlock.needsVoice: "只有确定是你的声音时，我才会解锁 Mac。请完整地说“请帮我解锁我的电脑”，并确认 Settings › My voice 里没有选择 Everyone。",
        Unlock.newVoice: "你录制的声音变了，所以需要再输入一次 Mac 的密码。请在 Mac 上打开 Settings › My voice 输入。",
        Unlock.changed: "保存的密码已经不对，所以我把它删掉了。请在 Mac 上打开 Settings › My voice，保存新密码。",
        Unlock.unreadable: "macOS 不让我读取保存的密码。请在 Mac 上打开 Settings › My voice，点击 Try it，然后选择“始终允许”。如果登录钥匙串会随屏幕一起锁定，请在“钥匙串访问”中关闭这个设置。",
        Unlock.cantCheck: "macOS 刚才没能核对密码，所以我没有使用它。请稍后再试。",
        Unlock.mayNotType: "我没有在锁定屏幕上输入的权限。请在 Mac 上打开 Settings › Permissions，允许它。",
        Unlock.noLockScreen: "没有看到 Mac 的锁定屏幕，所以我什么也没有输入。请稍后再试。",
        Unlock.interrupted: "Mac 的锁定屏幕上出现了别的内容，所以我停止了输入。请稍后再试。",
        Unlock.noEffect: "我输入了密码，但 Mac 仍然锁定。",
        Unlock.gaveUp: "前几次都没能解锁 Mac，所以我不再尝试。请先在 Mac 上自己登录一次。",
        Unlock.stopped: "好的，已停止。Mac 仍然锁定。",
        // What went wrong
        "Couldn't start Claude Code. Check Settings › General › Claude CLI path.": "无法启动 Claude Code。请在 Mac 上检查 Settings › General › Claude CLI path。",
        "Something went wrong.": "出错了。",
        "I can't reach Claude. Check your internet connection, then ask again.": "无法连接 Claude。请检查 Mac 的网络，然后再说一次。",
        AppSettings.serviceUnreachable: "无法连接你选择的 AI 服务。请检查 Mac 的网络，然后再说一次。",
        AppSettings.noServiceChosen: "请先选择一个 AI。选择窗口已在 Mac 上打开。",
        AppSettings.engineMissing: "Mac 上还没有安装 Claude Code。无论选择哪个 AI 都需要它。你可以在 Mac 上打开的窗口中安装。",
        AppSettings.serviceIncomplete: "你选择的 AI 服务还没有设置好。请在 Mac 的 Settings › General 中填写密钥。",
        "Your Mac is locked, so Aurafall can't use your apps. Sign in on it first, then try again.": "Mac 已锁定，Aurafall 无法使用你的应用。请先在 Mac 上登录，然后再试。",
        "The Mac is being locked. Sign in, then try again.": "Mac 正在锁定。请登录后再试。",
        "The battery is too low to stay awake. Plug in the charger first.": "电量太低，无法保持唤醒。请先接上充电器。",
        "The Mac is too hot to stay awake. Let it cool down first.": "Mac 太热，无法保持唤醒。请先让它降温。",
        "macOS didn't let Aurafall keep the Mac awake.": "macOS 不允许 Aurafall 让 Mac 保持唤醒。",
        "Part of the phone app is missing. Install Aurafall again on your Mac.": "手机页面缺少文件。请在 Mac 上重新安装 Aurafall。",
        // About how it tells things
        "Done.": "好了。", "Clicked.": "已点击。", "Typed it.": "已输入。", "Sent to Sentient.": "已发送给 Sentient。",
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
        "Your Mac is busy with a request. You can scroll once it's done.": "Mac 正在处理请求，完成后才能滚动。",
        "Somebody is using your Mac right now.": "有人正在使用 Mac。",
        "Aurafall isn't allowed to scroll yet. On your Mac, turn on Accessibility for it in System Settings.": "Aurafall 还没有滚动权限。请在 Mac 的“系统设置”中为它打开“辅助功能”。",
        "There is no window to scroll on your Mac.": "Mac 上没有可以滚动的窗口。",
        "That reply is gone.": "这条回复已经不在了。",
        "That request isn't complete.": "请求不完整。",
        ChineseSpeech.mandarin.isOff: "这台 Mac 还没有开启中文识别。请在 Mac 上打开 Aurafall › Settings › Phone，开启“Understand Chinese”，或者打字。",
        ChineseSpeech.mandarin.isDownloading: "Mac 正在下载中文识别模型。请过一分钟再试，或者打字。",
        ChineseSpeech.mandarin.hasFailed: "Mac 没能下载中文识别模型。请在 Mac 上打开 Aurafall › Settings › Phone，点击“Try again”，或者打字。",
        ChineseSpeech.didNotWork: "Mac 没能识别这段录音。请再说一遍，或者打字。",
    ]
}
