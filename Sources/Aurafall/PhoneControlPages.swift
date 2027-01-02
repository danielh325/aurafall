import AVFoundation
import Foundation

/// What a phone shows under "Settings": the same as the Mac's own pages, as far as it is of use from afar.
extension PhoneControls {
    func all(_ t: Words) -> [JSON] {
        [general(t), voice(t), alerts(t), tasks(t), saved(t), teach(t), stayAwake(t), usage(t), protected(t)]
    }

    private func page(_ id: String, _ title: String, _ detail: String, _ sections: [JSON]) -> JSON { ["id": id, "title": title, "detail": detail, "sections": sections] }
    private func section(_ title: String, _ rows: [JSON?], note: String? = nil) -> JSON {
        var section: JSON = ["title": title, "rows": rows.compactMap { $0 }]
        section["note"] = note
        return section
    }

    // MARK: Rows

    /// A setting with a value, as it is now.
    private func setting(_ key: String, _ type: String, _ title: String, detail: String? = nil, isOn: Bool = true, _ more: JSON = [:]) -> JSON? {
        guard let item = SettingsFile.items.first(where: { $0.key == key }), let check = Self.open[key] else { return nil }
        var row: JSON = ["key": key, "type": type, "title": title, "value": item.get(settings), "enabled": isOn]
        row["detail"] = detail
        row["owner"] = check?.rawValue
        return row.merging(more) { $1 }
    }
    private func info(_ title: String, _ value: String) -> JSON { ["type": "info", "title": title, "value": value] }
    private func text(_ text: String) -> JSON { ["type": "note", "title": text] }
    private func item(_ title: String, _ detail: String, badge: String? = nil, _ actions: [JSON]) -> JSON {
        var row: JSON = ["type": "item", "title": title, "detail": detail, "actions": actions]
        row["badge"] = badge
        return row
    }
    private func button(_ action: JSON, isOn: Bool = true) -> JSON { ["type": "button", "title": action["title"] ?? "", "enabled": isOn, "actions": [action]] }

    /// `ask`: what the phone asks before it does it. `form`: what is filled in first, with `values` in it.
    private func action(_ what: String, on id: String = "", _ title: String, ask: String? = nil, isDanger: Bool = false, owner: Check? = nil, form: String? = nil, values: JSON? = nil, isNew: Bool = false) -> JSON {
        var action: JSON = ["do": what, "on": id, "title": title]
        action["ask"] = ask
        if isDanger { action["danger"] = true }
        action["owner"] = owner?.rawValue
        if let form { (action["form"], action["values"]) = (form, values ?? [:]) }
        if let values, !isNew { action["was"] = Self.stamp(values) }
        return action
    }

    // MARK: Pages

    private func general(_ t: Words) -> JSON {
        let ai = settings.mustChooseAI ? t("Not chosen yet", "尚未选择") : settings.provider == .other ? settings.serviceModel : settings.provider.rawValue
        let speeds = ActionSpeed.allCases.map { option($0.rawValue, ["Deliberate": t("Deliberate", "慢"), "Balanced": t("Balanced", "适中"), "Fast": t("Fast", "快")][$0.rawValue] ?? $0.rawValue) }
        let models = SpeedTier.allCases.map { option($0.rawValue, ($0 == .standard ? t("Default", "默认") : t("Smartest", "最聪明")) + " (\($0.model))") }
        return page("general", t("General", "通用"), t("AI and control", "AI 与操作"), [
            section("AI", [info(t("Service", "服务"), ai), settings.provider == .claude && !settings.mustChooseAI ? setting("model", "choice", t("Model", "模型"), ["options": models]) : nil],
                    note: t("The service and its key can only be changed on your Mac.", "服务和密钥只能在 Mac 上修改。")),
            section(t("Control", "操作"), [
                setting("actionSpeed", "choice", t("Action speed", "操作速度"), ["options": speeds]),
                setting("mouseSpeed", "slider", t("Mouse speed", "鼠标速度"), ["min": 0, "max": 1, "step": 0.05, "unit": "%"]),
            ]),
        ])
    }

    /// macOS takes a moment to list its voices, and the phone asks twice a second.
    private static var voices: (at: Date, english: [(String, String)], mandarin: [(String, String)])?
    private static func macVoices() -> (english: [(String, String)], mandarin: [(String, String)]) {
        if let voices, Date().timeIntervalSince(voices.at) < 60 { return (voices.english, voices.mandarin) }
        let found = (Speaker.voices().map { ($0.identifier, Speaker.label($0)) }, ChineseVoice.voices().map { ($0.identifier, ChineseVoice.label($0)) })
        voices = (Date(), found.0, found.1)
        return found
    }

    private func voice(_ t: Words) -> JSON {
        let mac = Self.macVoices(), speaks = settings.speakReplies
        // The first natural voice is what an empty choice means.
        func options(_ natural: [(id: String, name: String)], _ others: [(String, String)], _ name: (String) -> String) -> [JSON] {
            natural.enumerated().map { option($0 == 0 ? "" : $1.id, name($1.name) + t(" (natural)", "（自然）")) } + others.map { option($0.0, $0.1) }
        }
        let chinese: String? = switch ChineseSpeech.shared.state {
        case .checking, .downloading: t("Your Mac is still downloading it.", "Mac 仍在下载。")
        case .failed: t("The download didn't work. Try again on your Mac.", "下载失败。请在 Mac 上重试。")
        case .off, .ready: nil
        }
        return page("voice", t("Voice and language", "声音与语言"), t("Voices, speed, Chinese, listening", "声音、语速、中文、聆听"), [
            section(t("Spoken replies", "语音回复"), [
                setting("readRepliesAloud", "toggle", t("Read replies aloud", "朗读回复")),
                setting("voice", "choice", t("English voice", "英文声音"), isOn: speaks, ["options": options(NaturalVoice.voices, mac.english) { $0 }]),
                setting("mandarinVoice", "choice", t("Mandarin voice", "普通话声音"), isOn: speaks, ["options": options(NaturalVoice.mandarinVoices, mac.mandarin) { $0 == "Female" ? t("Female", "女声") : t("Male", "男声") }]),
                setting("speechSpeed", "slider", t("Speed", "语速"), isOn: speaks, ["min": Tempo.range.lowerBound, "max": Tempo.range.upperBound, "step": 0.1, "unit": "×"]),
            ], note: t("Also for replies your Mac sends to this phone.", "也适用于 Mac 发送到这部手机的回复。")),
            section(t("Chinese", "中文"), [setting("understandChinese", "toggle", t("Understand Chinese", "听懂中文"), detail: chinese)]),
            section(t("Listening on your Mac", "Mac 上的聆听"), [
                setting("sendVoiceWhenIPause", "toggle", t("Send when I stop talking", "停顿后自动发送")),
                setting("listeningSounds", "toggle", t("Listening sounds", "聆听提示音")),
                setting("listenForName", "toggle", t("Listen for its name", "听到名字时唤醒"), detail: t("The microphone of your Mac then stays on.", "Mac 的麦克风会一直开着。")),
                settings.wakeByName ? setting("name", "text", t("Name", "名字"), ["limit": 40, "hint": WakeName.standard]) : nil,
                settings.wakeByName ? setting("sayHiBack", "toggle", t("Say hi and bye back", "打招呼和道别"), isOn: speaks) : nil,
            ]),
        ])
    }

    private func alerts(_ t: Words) -> JSON {
        let apps: [JSON?] = settings.watchChats ? ChatApp.allCases.map { app in
            setting("chatAlertApps", "toggle", app == .terminal ? t(app.name, "终端里的 Claude Code 和 Codex") : app.name, ["key": "chatAlertApps/\(app.rawValue)", "value": settings.watchedChatApps.contains(app)])
        } : []
        let quiet = settings.quietHours
        return page("alerts", t("Alerts and quiet hours", "提醒与安静时段"), quiet ? "\(Self.time(settings.quietFrom)) – \(Self.time(settings.quietTo))" : t("Quiet hours off", "安静时段已关闭"), [
            section(t("AI alerts", "AI 提醒"), [setting("chatAlerts", "toggle", t("Tell me when AI chats finish or need input", "AI 聊天完成或需要我时告诉我"))] + apps
                + [setting("usageAlerts", "toggle", t("Tell me when my ChatGPT or Claude usage has reset", "ChatGPT 或 Claude 用量重置时告诉我"))]),
            section(t("Quiet hours", "安静时段"), [
                setting("quietHours", "toggle", t("Quiet hours", "安静时段")),
                quiet ? setting("quietFrom", "time", t("From", "从")) : nil, quiet ? setting("quietTo", "time", t("To", "到")) : nil,
            ], note: t("Alerts and sounds wait then. If you ask for something, you get a quiet answer. Your Mac and your phone each go by their own clock.", "期间提醒和提示音都会等待。你主动提问时，会小声回答。Mac 和手机各按自己的时钟。")),
        ])
    }
    private static func time(_ minutes: Int) -> String { String(format: "%d:%02d", minutes / 60, minutes % 60) }

    private func tasks(_ t: Words) -> JSON {
        let waiting = scheduler.waiting, over = TaskSettings.finished(scheduler.tasks)
        func state(_ task: ScheduledTask) -> String {
            if scheduler.looking == task.id { return t("Checking…", "正在检查…") }
            return switch task.state {
            case .waiting: t("Waiting", "等待中"); case .acting, .following: t("Running", "执行中"); case .done: t("Done", "已完成"); case .expired: t("Expired", "已过期")
            case .failed: t("Didn't work", "未成功"); case .stopped: t("Stopped", "已停止")
            }
        }
        func sends(_ message: ScheduledTask.Message?) -> String? { message.map { t("Sends “\($0.text)” to “\($0.chat)” in \($0.app)", "在 \($0.app) 的“\($0.chat)”里发送“\($0.text)”") } }
        let rows = waiting.map { task -> JSON in
            let when = task.condition ?? task.at.map(t.clock) ?? t("Right away", "马上")
            let every = task.every.map { t("Checks every \(t.time($0))", "每 \(t.time($0))检查一次") + (task.place.map { t(" in \($0.name)", "（\($0.name)）") } ?? "") }
            let last = task.state != .waiting ? nil : task.lastLook.map { t("Last check \(t.clock($0)): ", "上次检查 \(t.clock($0))：") + (task.problem ?? task.seen ?? t("not yet", "尚未发生")) }
            let detail = [t("When: ", "当：") + when, sends(task.message), every, t("Gives up: ", "最晚：") + t.clock(task.giveUp), last].compactMap { $0 }.joined(separator: "\n")
            let isWaiting = task.state == .waiting
            return item(task.action, detail, badge: state(task), (isWaiting ? [
                action("task.edit", on: "\(task.id)", t("Edit", "修改"), form: "taskEdit", values: Self.values(of: TaskDraft(task, asNew: false), task)),
                action("task.run", on: "\(task.id)", t("Run now", "现在执行"), ask: t("Do it now, without waiting for its time or condition?", "不等时间或条件，现在就执行吗？")),
            ] : []) + [action("task.cancel", on: "\(task.id)", isWaiting ? t("Cancel task", "取消任务") : t("Stop", "停止"), ask: isWaiting ? t("Cancel this task?", "取消这个任务吗？") : t("Stop this task?", "停止这个任务吗？"), isDanger: true)])
        }
        let numbered = shortcuts.all.map { shortcut in
            item("\(shortcut.number) · \(shortcut.action)", [Self.summary(shortcut, t), sends(shortcut.message)].compactMap { $0 }.joined(separator: "\n"),
                 badge: shortcuts.started(shortcut).map { $0.state == .waiting ? t("Waiting", "等待中") : t("Running", "执行中") }, [
                action("shortcut.edit", on: shortcut.id.uuidString, t("Edit", "修改"), form: "shortcut", values: Self.values(of: TaskDraft(shortcut), nil)),
                action("shortcut.delete", on: shortcut.id.uuidString, t("Delete", "删除"), ask: t("Delete shortcut \(shortcut.number)?", "删除 \(shortcut.number) 号快捷任务吗？"), isDanger: true),
            ])
        }
        let finished = over.prefix(20).map { task in
            item(task.action, [task.ended.map { t.clock($0) }, task.result].compactMap { $0 }.joined(separator: "\n"), badge: state(task), [
                action("task.add", t("Again…", "再来一次…"), form: "task", values: Self.values(of: TaskDraft(task, asNew: true), nil), isNew: true),
                action("task.remove", on: "\(task.id)", t("Remove from list", "从列表移除"), isDanger: true),
            ])
        }
        let new = Self.values(of: TaskDraft(), nil), free = shortcuts.free(), blank = Self.values(of: TaskDraft(shortcut: free), nil)
        return page("tasks", t("Tasks and shortcuts", "任务与快捷任务"), t("\(waiting.count) waiting, \(shortcuts.all.count) shortcut\(shortcuts.all.count == 1 ? "" : "s")", "\(waiting.count) 个等待中，\(shortcuts.all.count) 个快捷任务"), [
            section(t("Waiting", "等待中"), (rows.isEmpty ? [text(t("Nothing is waiting.", "没有等待中的任务。"))] : rows) + [button(action("task.add", t("New task", "新任务"), form: "task", values: new, isNew: true))],
                    note: t("Done once, at a set time or when something happens. Your Mac has to be unlocked then.", "在设定的时间或某件事发生时执行一次。届时 Mac 必须已解锁。")),
            section(t("Shortcuts", "快捷任务"), numbered + [button(action("shortcut.add", t("New shortcut", "新快捷任务"), form: "shortcut", values: blank, isNew: true), isOn: free != nil)],
                    note: t("Say or type a shortcut's number to start it.", "说出或输入编号即可开始。")),
        ] + (finished.isEmpty ? [] : [section(t("Finished", "已结束"), finished)]))
    }
    static func summary(_ shortcut: TaskShortcut, _ t: Words) -> String {
        guard t.isChinese else { return shortcut.summary }
        let span = shortcut.giveUpMinutes.map(t.time) ?? ""
        return switch shortcut.when {
        case .now: "马上"
        case .at(let hour, let minute): "下一个 \(time(hour * 60 + minute))，之后最多再试 \(span)"
        case .condition(let text): "当 \(text)，每 \(t.time(shortcut.every ?? 5))检查一次，最多等 \(span)"
        }
    }

    private func saved(_ t: Words) -> JSON {
        let relearn = Relearn.shared, all = routines.all
        let few = 30   // the phone gets all of the page at once
        let rows = routines.ranked.prefix(few).map { saved -> JSON in
            let isRunning = relearn.running == saved.words, outcome = relearn.outcome.flatMap { $0.words == saved.words ? $0.text : nil }
            let also = saved.others.isEmpty ? nil : t("Also: ", "也可以说：") + saved.others.map(saved.shown).joined(separator: " · ")
            return item(saved.shown, [saved.summary(limit: 4, in: t.isChinese ? .zh : .en), also, outcome].compactMap { $0 }.joined(separator: "\n"), badge: isRunning ? t("Relearning…", "正在重新学习…") : nil, isRunning ? [] : [
                action("routine.rename", on: saved.words, t("Edit phrase", "修改说法"), form: "phrase", values: ["phrase": saved.shown], isNew: true)] + (saved.blanks > 0 ? [] : [
                action("routine.relearn", on: saved.words, t("Relearn", "重新学习"), form: "relearn", values: ["request": saved.request], isNew: true)]) + [
                action("routine.forget", on: saved.words, t("Forget", "忘掉"), ask: t("Forget “\(saved.shown)”? It can be learned again when you next ask for it.", "忘掉“\(saved.shown)”吗？下次你再要求时可以重新学会。"), isDanger: true),
            ])
        }
        return page("routines", t("Saved routines", "已保存的流程"), "\(all.count)", [
            section(t("What it does without the AI", "不经过 AI 直接执行"), rows.isEmpty ? [text(t("No saved routines yet. \(AppName.current) saves repeatable actions automatically.", "还没有保存的流程。\(AppName.current) 会自动保存可以重复的操作。"))] : rows + (all.count > few ? [text(t("\(all.count - few) more are on your Mac, in Settings › General › Routines.", "另外 \(all.count - few) 个在 Mac 的“设置 › 通用 › 流程”里。"))] : [])),
        ])
    }

    private func teach(_ t: Words) -> JSON {
        let rules = TeachRules.shared
        let sections = TeachRule.Section.allCases.flatMap { part -> [JSON] in
            let id = part.rawValue, name = part == .say ? t("How to say things", "怎么说") : t("How to do things", "怎么做"), all = rules.rules(part)
            let rows = all.map { rule in
                item(rule.wish, rule.isAlways ? t("Always", "始终") : t("When \(rule.when)", "当\(rule.when)"), badge: rule.isPaused ? t("Paused", "已暂停") : nil, [
                    action("rule.edit", on: rule.id.uuidString, t("Edit", "修改"), form: "rule", values: Self.values(of: rule)),
                    action(rule.isPaused ? "rule.resume" : "rule.pause", on: rule.id.uuidString, rule.isPaused ? t("Resume", "恢复") : t("Pause", "暂停")),
                    action("rule.delete", on: rule.id.uuidString, t("Delete", "删除"), ask: t("Delete this rule?", "删除这条规则吗？"), isDanger: true),
                ])
            }
            let merged = TeachMerge.shared.done.filter { $0.kept.section == part }.reversed().map { one in
                item(one.kept.text, t("Now also stands for: \(one.gone.text)", "现在也代表：\(one.gone.text)"), [action("merge.undo", on: one.id.uuidString, t("Undo", "撤销"))])
            }
            let blank = Self.values(of: TeachRule(section: part, when: "", wish: ""), isNew: true)
            return [section(name, (rows.isEmpty ? [text(t("No rules yet", "还没有规则"))] : rows) + [button(action("rule.add", on: id, t("Add rule", "添加规则"), form: "rule", values: blank, isNew: true))])]
                + (merged.isEmpty ? [] : [section(name + t(": merged, as they said the same", "：意思相同，已合并"), merged)])
        }
        return page("teach", t("Teach", "教学"), t(rules.all.count == 1 ? "1 rule" : "\(rules.all.count) rules", "\(rules.all.count) 条规则"), sections + [
            section(t("What it has learned", "学到的内容"), [text(t("Feedback on replies, the 30 examples and custom instructions are on your Mac, in Settings.", "对回复的反馈、30 个示例和自定义说明在 Mac 的“设置”中。"))]),
        ])
    }

    private func stayAwake(_ t: Words) -> JSON {
        let isOn = away.isOn, minutes = settings.awakeMinutes
        let state = !isOn ? t("Off", "关闭") : away.timeLeft == nil ? t("On, no time limit", "已开启，不限时间") : t("On until \(t.clock(away.until))", "开启至 \(t.clock(away.until))")
        let times = (StayAwakeSettings.times + (StayAwakeSettings.times.contains(minutes) ? [] : [minutes])).map { option($0, $0 == 0 ? t("No limit", "不限时间") : t.time($0)) }
        var now: [JSON] = [info(t("Stay awake", "保持唤醒"), state)]
        if isOn {
            if away.timeLeft != nil { now.append(button(action("awake.more", t("30 minutes more", "延长 30 分钟"), owner: .always))) }
            now.append(button(action("awake.stop", t("Stop", "停止"))))
        } else {
            now.append(button(action("awake.start", t("Start", "开始"), owner: .always)))
        }
        return page("awake", t("Stay awake", "保持唤醒"), state, [
            section(t("Now", "现在"), now, note: t("Your Mac and its screen stay on, so it doesn't lock by itself. This phone checks that it's you first.", "Mac 和屏幕会保持开启，不会自动锁定。手机会先确认是你本人。")),
            section(t("When it starts", "开始时"), [
                setting("awakeMinutes", "choice", t("For", "时长"), isOn: !isOn, ["options": times]),
                setting("awakeWithLidClosed", "toggle", t("Keep running when I close the lid", "合盖后继续运行"), detail: t("Locks when the lid is opened. Don't put it in a bag, it can overheat.", "打开盖子时会锁定。不要放进包里，可能过热。"), isOn: !isOn),
                setting("awakeBlackScreen", "toggle", t("Black screen when I start", "开始时黑屏"), detail: t("After \(Int(Away.startGrace)) seconds, any touch locks your Mac.", "\(Int(Away.startGrace)) 秒后，任何触碰都会锁定 Mac。"), isOn: !isOn),
                setting("awakeBattery", "choice", t("On battery, stops at", "使用电池时，停止于"), ["options": StayAwakeSettings.batteries.map { option($0, "\($0)%") }]),
            ]),
        ])
    }

    private func usage(_ t: Words) -> JSON {
        let minutes = Int(settings.usageWeekSeconds / 60), time = minutes == 0 ? t("Less than a minute", "不到一分钟") : t.time(minutes)
        return page("usage", t("Usage", "用量"), t("This week: \(time)", "本周：\(time)"), [
            section(t("This week", "本周"), [
                info(t("Active time", "使用时间"), time), info(t("Tokens", "Token"), settings.usageWeekTokens.formatted()),
                info(t("Estimated API cost", "估算的 API 费用"), settings.usageWeekCost.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))),
            ], note: t("Based on Claude Code's prices. It's only an estimate, not a bill.", "根据 Claude Code 的价格估算，不是账单。")),
        ])
    }

    /// Whoever holds an unlocked phone must not be able to loosen these.
    private func protected(_ t: Words) -> JSON {
        func level(_ level: ConfirmKind.Level?) -> String { switch level ?? .ask { case .never: t("Don't ask", "不询问"); case .countdown: t("Countdown", "倒计时"); case .ask: t("Ask me", "询问我") } }
        func name(_ kind: ConfirmKind) -> String {
            switch kind {
            case .sending: t(kind.title, "发送"); case .money: t(kind.title, "购买和付款"); case .deleting: t(kind.title, "永久删除"); case .closing: t(kind.title, "关闭未保存的内容")
            case .agents: t(kind.title, "启动编程助手"); case .shortcuts: t(kind.title, "开始我的快捷任务"); case .other: t(kind.title, "其他无法撤销的操作")
            }
        }
        let check = VoiceCheck.shared, here = settings.confirmLevels, far = settings.farConfirmLevels
        let who = !settings.onlyMyVoice ? t("Everyone", "所有人") : settings.alsoGuests ? t("People I add", "我添加的人") : t("Only me", "只有我")
        func allowed(_ isAllowed: Bool) -> String { isAllowed ? t("Allowed", "已允许") : t("Not allowed", "未允许") }
        return page("safety", t("Safety", "安全"), t("Can only be changed on your Mac", "只能在 Mac 上修改"), [
            section(t("Confirmations", "确认"), ConfirmKind.allCases.map { info(name($0), here[$0] == far[$0] ? level(here[$0]) : t("Mac: \(level(here[$0])) · Phone or away: \(level(far[$0]))", "Mac：\(level(here[$0])) · 手机或离开时：\(level(far[$0]))")) }
                + [info(t("Countdown", "倒计时"), t("\(Int(settings.confirmSeconds)) s", "\(Int(settings.confirmSeconds)) 秒"))], note: t("Before it does something that matters.", "在执行重要操作之前。")),
            section(t("Whose voice counts", "听谁的声音"), [
                info(t("Listens to", "听从"), who),
                info(t("Voice learning", "语音学习"), check.isOn && settings.learnFromRequests ? t("On", "开启") : t("Off", "关闭")),
                info(t("Requests learned across devices", "所有设备已学习的请求数"), String(check.adaptation.count)),
                settings.onlyMyVoice && !check.isOn ? text(t("Your voice isn't recorded yet, so it listens to everyone.", "还没有录制你的声音，所以会听从所有人。")) : nil,
                settings.alsoGuests && !check.guests.isEmpty ? info(t("People", "其他人"), check.guests.joined(separator: ", ")) : nil,
            ]),
            section(t("Mac permissions", "Mac 权限"), [
                info(t("Screen Recording", "屏幕录制"), allowed(Permissions.screen)), info(t("Accessibility", "辅助功能"), Permissions.someAppsOnly ? t("Some apps only", "仅部分应用") : allowed(Permissions.accessibility)),
                info(t("Microphone and speech", "麦克风与语音"), allowed(Permissions.voice)),
            ]),
        ])
    }
}
