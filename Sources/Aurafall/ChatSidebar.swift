import AppKit
import ApplicationServices

/// One element of a window, in the order they are in it.
struct WindowPart: Equatable, Sendable {
    var role: String, depth: Int, label = "", value = "", url: URL?, classes = ""

    /// Chromium's cards and rows say who they are, so nothing but their labels and texts is read.
    static func read(_ window: AXUIElement, upTo limit: Int = 4000, for seconds: TimeInterval = 2, untilPage: Bool = false) -> [WindowPart]? {
        let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute, "AXURL", "AXDOMClassList"] as CFArray
        let end = Date() + seconds
        var parts: [WindowPart] = [], pending = [(window, 0)]
        while let (item, depth) = pending.popLast() {
            guard parts.count < limit, Date() < end else { return nil }   // half a list would look as if chats had gone
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, names, [], &values) == .success, let got = values as? [CFTypeRef], got.count == 7 else {
                if parts.isEmpty { return nil }
                continue
            }
            func text(_ i: Int) -> String { (got[i] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            parts.append(WindowPart(role: text(0), depth: depth, label: text(1).isEmpty ? text(2) : text(1), value: text(3), url: got[5] as? URL, classes: (got[6] as? [String])?.joined(separator: " ") ?? ""))
            if untilPage, parts.last?.role == "AXWebArea" { return parts }   // its title is all that is wanted
            if let children = got[4] as? [AXUIElement] { pending += children.reversed().map { ($0, depth + 1) } }
        }
        return parts
    }

    /// The texts inside the part at `i`.
    static func texts(in parts: [WindowPart], at i: Int) -> [String] {
        parts[(i + 1)...].prefix { $0.depth > parts[i].depth }.filter { $0.role == kAXStaticTextRole && !$0.value.isEmpty }.map(\.value)
    }
}

/// Reads the lists of chats that apps show beside the open one.
enum ChatSidebar {
    /// nil if there is no list, such as with the sidebar closed.
    static func claude(_ parts: [WindowPart]) -> [SeenChat]? {
        let chats = parts.indices.compactMap { i -> SeenChat? in
            let link = parts[i]
            guard link.role == "AXLink", let url = link.url, let key = chatKey(url), let title = WindowPart.texts(in: parts, at: i).first else { return nil }
            // "Trip to Rome Running"; without a status it is only the title.
            let status = link.label.hasPrefix(title) ? String(link.label.dropFirst(title.count)) : link.label.hasSuffix(title) ? String(link.label.dropLast(title.count)) : ""
            return SeenChat(app: .claude, key: key, agent: "Claude", place: .desktop, title: title, state: state(status), host: "com.anthropic.claudefordesktop")
        }
        return chats.isEmpty ? nil : chats
    }
    static func chatKey(_ url: URL) -> String? {
        let path = url.pathComponents
        return url.host() == "claude.ai" && path.count == 3 && path[1] == "chat" ? "claude.ai/chat/" + path[2] : nil
    }

    static func harness(_ parts: [WindowPart]) -> [SeenChat]? {
        let chats = parts.indices.compactMap { i -> SeenChat? in
            guard parts[i].role == kAXRowRole, parts[i].classes.contains("sessionRow") else { return nil }
            let texts = WindowPart.texts(in: parts, at: i)
            var marks = texts.prefix { isMark($0) }
            if let next = texts.dropFirst(marks.count).first, isAge(next) { marks = marks.dropLast() }   // a chat that is called "Running"
            guard let title = texts.dropFirst(marks.count).first else { return nil }
            let states = marks.map(state)
            // A finished chat whose helpers are still at work isn't over.
            let input = states.first { if case .needsInput = $0 { return true }; return false }
            let now = input ?? states.first { $0 == .running } ?? states.first ?? .quiet
            return SeenChat(app: .harness, key: title, hasLastingKey: false, agent: "DeepSeek Harness", place: nil, title: title, state: now, host: "com.deepseek.dsh")
        }
        return chats.isEmpty ? nil : chats
    }

    private static let running: Set<String> = ["running", "进行中", "运行中", "正在运行", "responding", "正在回复"]
    private static let finished: Set<String> = ["completed", "已完成", "unread response", "unread", "未读回复", "有未读回复", "未读"]
    private static let questions: Set<String> = ["waiting for answer", "waiting for your answer", "等待回答", "等你回答"]
    private static let approvals: Set<String> = ["needs approval", "waiting for approval", "plan awaiting review", "等待审批", "计划待审", "需要批准"]
    private static let input: Set<String> = ["needs input", "waiting for input", "waiting for user", "等待输入", "等待用户"]

    private static func isMark(_ text: String) -> Bool {
        let text = tidy(text)
        return state(text) != .waiting && !text.isEmpty
    }
    /// "3d", "now": how long ago, which comes after the title.
    private static func isAge(_ text: String) -> Bool { text.wholeMatch(of: #/\d+ ?(s|m|h|d|w|mo|y|min|hr|秒|分钟|分|小时|天|周|个月|月|年)前?|now|just now|刚刚/#) != nil }
    private static func tidy(_ text: String) -> String { text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
    private static func hasHelpers(_ text: String) -> Bool { text.wholeMatch(of: #/\d+ (subagents? running|个子智能体运行中)/#) != nil }

    /// What a status next to a title means. An unknown one is no proof of anything, so the chat isn't over.
    static func state(_ status: String) -> SeenChat.State {
        let status = tidy(status)
        if status.isEmpty { return .quiet }
        if running.contains(status) || hasHelpers(status) { return .running }
        if finished.contains(status) { return .ended(.finished) }
        if questions.contains(status) { return .needsInput(.question) }
        if approvals.contains(status) { return .needsInput(.approval) }
        if input.contains(status) { return .needsInput(.input) }
        return .waiting
    }
}

/// What is in front of the user right now.
struct OpenView: Equatable, Sendable {
    var app: String
    var titles: [String] = []
    var chat: String?   // its lasting key, where the app has one

    init(app: String, titles: [String] = [], chat: String? = nil) { (self.app, self.titles, self.chat) = (app, titles, chat) }

    init(app: String, window: String, parts: [WindowPart]) {
        self.app = app
        let pages = parts.filter { $0.role == "AXWebArea" }
        chat = pages.lazy.compactMap { $0.url.flatMap(ChatSidebar.chatKey) }.first
        titles = [window] + pages.map(\.label)
        // Orca's window is always called Orca. The open tab has another colour.
        if app == ClaudeCodeRecords.orca { titles += parts.indices.filter { parts[$0].role == kAXButtonRole && parts[$0].classes.contains("bg-pill-active-bg") }.flatMap { [parts[$0].label] + WindowPart.texts(in: parts, at: $0) } }
        if app == "com.deepseek.dsh" { titles += parts.indices.filter { parts[$0].classes.contains("sessionRow") && parts[$0].classes.contains("_selected") }.map { parts[$0].label } }
    }

    func shows(_ chat: SeenChat) -> Bool {
        guard chat.host == app else { return false }
        if let open = self.chat, chat.key.hasPrefix("claude.ai/chat/") { return open == chat.key }
        let title = Self.plain(chat.title)
        return title.count >= 2 && titles.contains { Self.plain($0).contains(title) }
    }
    /// Long titles are cut off in some places.
    static func plain(_ text: String) -> String { String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))) }
}
