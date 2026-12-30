import Foundation

/// What a phone fills in: the fields of each form, what is in them, and what the Mac makes of the answers. Whether they are possible is up to the same rules as in the Mac's own settings.
extension PhoneControls {
    private static let checks = [1, 2, 5, 10, 15, 30, 60, 120, 240, 720], spans = [30, 60, 120, 240, 480, 1440]
    /// A time to give up that stays as it is.
    private static let asItIs = -1

    func forms(_ t: Words) -> JSON {
        [
            "task": task(t, title: t("New task", "新任务"), save: t("Start", "开始"), isNew: true),
            "taskEdit": task(t, title: t("Edit task", "修改任务"), save: t("Save", "保存"), isNew: false),
            "shortcut": shortcut(t),
            "rule": rule(t),
            "phrase": ["title": t("Edit phrase", "修改说法"), "save": t("Save", "保存"), "fields": [field("phrase", "lines", t("When you say", "当你说"), limit: 200)],
                       "note": t("The steps stay the same. The old phrase no longer starts them.", "步骤不变。原来的说法不再有效。")] as JSON,
            "relearn": ["title": t("Relearn", "重新学习"), "save": t("Run now", "现在执行"), "fields": [field("request", "lines", t("Ask for", "请求"), limit: ScheduledTask.textLimit)],
                        "note": t("Your Mac does this once, right away, and asks you as usual. If it works, the new steps replace the old ones.", "Mac 会马上执行一次，并照常询问你。成功后，新步骤会替换旧步骤。")] as JSON,
        ]
    }

    private func field(_ key: String, _ type: String, _ title: String, limit: Int? = nil, hint: String? = nil, options: [JSON]? = nil, when: [String: [Any]]? = nil, note: String? = nil) -> JSON {
        var field: JSON = ["key": key, "type": type, "title": title]
        field["limit"] = limit; field["hint"] = hint; field["options"] = options; field["when"] = when; field["note"] = note
        return field
    }
    func option(_ value: Any, _ title: String) -> JSON { ["value": value, "title": title] }

    // MARK: Tasks and shortcuts

    private func task(_ t: Words, title: String, save: String, isNew: Bool) -> JSON {
        let ends = Self.spans.map { option($0, t.time($0)) }
        return ["title": title, "save": save, "fields": [
            field("kind", "choice", t("When", "什么时候"), options: [option("condition", t("When something happens", "某件事发生时")), option("time", t("At a set time", "在设定的时间"))]),
            field("at", "moment", t("Time", "时间"), when: ["kind": ["time"]]),
        ] + shared(t) + [
            field("giveUp", "choice", t("Give up after", "最多等"), options: (isNew ? [] : [option(Self.asItIs, t("As it is now", "保持现在的设置"))]) + ends, when: ["kind": ["condition"]]),
            field("giveUp", "choice", t("If it can't then, try for", "如果当时不行，再试"), options: (isNew ? [] : [option(Self.asItIs, t("As it is now", "保持现在的设置"))]) + ends, when: ["kind": ["time"]]),
            awake(t),
        ], "note": isNew ? t("Start is your yes to all of it. It is done once, without asking again.", "点“开始”就表示你同意以上全部内容。只执行一次，不再询问。") : t("Save is your yes to all of it.", "点“保存”就表示你同意以上全部内容。")]
    }

    private func shortcut(_ t: Words) -> JSON {
        let spans = Self.spans.map { option($0, t.time($0)) }
        return ["title": t("Shortcut", "快捷任务"), "save": t("Save", "保存"), "fields": [
            field("number", "number", t("Number from 10 to 99", "编号（10 到 99）"), limit: 2),
            field("kind", "choice", t("When", "什么时候"), options: [option("condition", t("When something happens", "某件事发生时")), option("time", t("At a set time", "在设定的时间")), option("now", t("Right away", "马上"))]),
            field("at", "time", t("Time", "时间"), when: ["kind": ["time"]], note: t("Each start waits for the next time it is that late.", "每次开始后，等到下一个这个时间。")),
        ] + shared(t) + [
            field("giveUp", "choice", t("Give up after", "最多等"), options: spans, when: ["kind": ["condition"]]),
            field("giveUp", "choice", t("If it can't then, try for", "如果当时不行，再试"), options: spans, when: ["kind": ["time"]]),
            awake(t),
        ], "note": t("Saving starts nothing. Say or type the number to start it, on your phone or your Mac.", "保存不会开始任务。在手机或 Mac 上说出或输入编号即可开始。")]
    }

    private func shared(_ t: Words) -> [JSON] {
        let onCondition: [String: [Any]] = ["kind": ["condition"]], sends: [String: [Any]] = ["sends": [true]]
        func place(_ place: String) -> [String: [Any]] { ["kind": ["condition"], "place": [place]] }
        return [
            field("condition", "lines", t("Condition", "条件"), limit: ScheduledTask.textLimit, hint: t("My GPT usage has reset", "我的 GPT 用量已重置"), when: onCondition),
            field("place", "choice", t("Look in", "在哪里查看"), options: [option("app", t("An app", "一个应用")), option("page", t("A web page", "一个网页")), option("folder", t("A folder", "一个文件夹")),
                                                                         option("usage", t("ChatGPT and Codex usage", "ChatGPT 和 Codex 用量"))], when: onCondition),
            field("placeText", "text", t("App", "应用"), limit: 200, hint: "Terminal", when: place("app")),
            field("placeText", "text", t("Address", "网址"), limit: 2000, hint: "https://", when: place("page"), note: t("Keep the page open in a tab on your Mac.", "请在 Mac 上保持这个网页打开。")),
            field("placeText", "text", t("Folder", "文件夹"), limit: 1000, hint: "~/Downloads", when: place("folder")),
            field("reload", "toggle", t("Load it again for every check", "每次检查时重新加载"), when: place("page")),
            field("every", "choice", t("Check every", "检查间隔"), options: Self.checks.map { option($0, t.time($0)) }, when: onCondition),
            field("action", "lines", t("Do this", "要做的事"), limit: ScheduledTask.textLimit, hint: t("Send “Continue” in my ChatGPT chat", "在我的 ChatGPT 聊天里发送“继续”")),
            field("sends", "toggle", t("Send a message, word for word", "逐字发送一条消息")),
            field("message", "lines", t("Exact words", "消息内容"), limit: ScheduledTask.textLimit, when: sends),
            field("messageApp", "text", t("In the app", "在哪个应用"), limit: 200, hint: "ChatGPT", when: sends),
            field("chat", "text", t("Chat or person", "聊天或联系人"), limit: 200, hint: t("Its name, as shown there", "应用中显示的名称"), when: sends,
                  note: t("Only these words, in this chat, once.", "只在这个聊天里发送这段话，只发一次。")),
        ]
    }
    private func awake(_ t: Words) -> JSON { field("awake", "toggle", t("Keep my Mac awake until it's done", "完成之前让 Mac 保持唤醒"), when: ["kind": ["condition", "time"]]) }

    /// A form for something new, already filled in as on the Mac.
    static func values(of draft: TaskDraft, _ old: ScheduledTask?) -> JSON {
        var values: JSON = ["action": draft.action, "condition": draft.condition, "placeText": draft.placeText, "reload": draft.reload, "sends": draft.sends, "message": draft.message,
                            "messageApp": draft.messageApp, "chat": draft.chat, "awake": draft.keepsAwake]
        values["kind"] = switch draft.kind { case .condition: "condition"; case .time: "time"; case .now: "now" }
        values["place"] = switch draft.place { case .usage: "usage"; case .app: "app"; case .page: "page"; case .folder: "folder" }
        values["every"] = draft.every
        if draft.isShortcut {
            values["number"] = draft.number
            values["giveUp"] = draft.giveUpMinutes
            let time = Calendar.current.dateComponents([.hour, .minute], from: draft.at)
            values["at"] = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        } else {
            if let at = old?.at { values["at"] = Int(at.timeIntervalSince1970) }
            if old != nil { values["giveUp"] = asItIs }
        }
        return values
    }

    /// Puts the answers into the draft the Mac's own form uses, so that the same rules count.
    private static func fill(_ draft: inout TaskDraft, from v: JSON) throws {
        func text(_ key: String, _ limit: Int = ScheduledTask.textLimit) -> String { self.text(v[key], limit) }
        func flag(_ key: String) -> Bool { v[key] as? Bool == true }
        switch v["kind"] as? String { case "condition": draft.kind = .condition; case "time": draft.kind = .time; case "now" where draft.isShortcut: draft.kind = .now; default: throw ToolError.failed("Say when to do it.") }
        switch v["place"] as? String { case "usage": draft.place = .usage; case "page": draft.place = .page; case "folder": draft.place = .folder; default: draft.place = .app }
        (draft.condition, draft.action, draft.placeText, draft.reload) = (text("condition"), text("action"), text("placeText", 2000), flag("reload"))
        (draft.sends, draft.message, draft.messageApp, draft.chat) = (flag("sends"), text("message"), text("messageApp", 200), text("chat", 200))
        (draft.keepsAwake, draft.every) = (flag("awake"), v["every"] as? Int)
    }

    static func task(from v: JSON, over old: TaskDraft, now: Date = Date()) throws -> ScheduledTask {
        var draft = old
        try fill(&draft, from: v)
        if draft.kind == .time {
            guard let at = v["at"] as? Double else { throw ToolError.failed("Say when to do it.") }
            draft.at = Date(timeIntervalSince1970: at)
        }
        let start = draft.kind == .time ? draft.at : now
        switch v["giveUp"] as? Int {
        case asItIs:
            guard let before = old.old else { draft.giveUp = nil; break }
            // A new time moves the end along; the user chose how long, not until when.
            draft.giveUp = if draft.kind == .time, let at = before.at { draft.at + before.giveUp.timeIntervalSince(at) } else { before.giveUp }
        case let minutes?: draft.giveUp = start + Double(minutes) * 60
        case nil: draft.giveUp = nil
        }
        if let problem = draft.problem(now: now) { throw ToolError.failed(problem) }
        guard let task = draft.task else { throw ToolError.failed("Something is missing.") }
        return task
    }

    static func shortcut(from v: JSON, over old: TaskDraft, now: Date = Date()) throws -> TaskShortcut {
        var draft = old
        try fill(&draft, from: v)
        (draft.number, draft.giveUpMinutes) = (v["number"] as? Int, v["giveUp"] as? Int)
        if draft.kind == .time {
            guard let minutes = v["at"] as? Int, QuietHours.range.contains(minutes), let at = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now) else { throw ToolError.failed("That isn't a time of day.") }
            draft.at = at
        }
        if let problem = draft.problem(now: now) { throw ToolError.failed(problem) }
        guard let shortcut = draft.shortcut else { throw ToolError.failed("Something is missing.") }
        return shortcut
    }

    // MARK: Rules

    private func rule(_ t: Words) -> JSON {
        ["title": t("Rule", "规则"), "save": t("Save", "保存"), "fields": [
            field("always", "toggle", t("Always", "始终")),
            field("when", "lines", t("When", "当"), limit: TeachRule.whenLimit, hint: t("a task fails", "任务失败时"), when: ["always": [false]]),
            field("do", "lines", t("Do", "就"), limit: TeachRule.wishLimit, hint: t("Say why in one sentence", "用一句话说明原因")),
        ], "note": t("Rules never change what \(AppName.current) asks you first.", "规则不会改变 \(AppName.current) 事先要询问你的内容。")]
    }

    static func values(of rule: TeachRule, isNew: Bool = false) -> JSON { ["section": rule.section.rawValue, "always": rule.isAlways && !isNew, "when": rule.when, "do": rule.wish] }

    static func rule(from v: JSON, over old: TeachRule) throws -> TeachRule {
        var rule = old
        let isAlways = v["always"] as? Bool == true
        if let section = (v["section"] as? String).flatMap(TeachRule.Section.init(rawValue:)) { rule.section = section }
        (rule.when, rule.wish) = (isAlways ? "" : text(v["when"], TeachRule.whenLimit), text(v["do"], TeachRule.wishLimit))
        if let problem = RuleForm.problem(rule, isAlways: isAlways) { throw ToolError.failed(problem) }
        return rule
    }
}
