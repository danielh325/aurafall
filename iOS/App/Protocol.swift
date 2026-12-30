import Foundation

/// The languages the Mac understands and answers in. English is what it assumes when nobody says otherwise.
nonisolated enum Lang: String, Codable {
    case en, zh, auto

    init(code: String?) { self = code == "zh" ? .zh : .en }

    /// For sentences that come without their language.
    static func written(_ text: String) -> Lang { text.unicodeScalars.contains(where: \.properties.isIdeographic) ? .zh : .en }
}

/// Something Aurafall won't do without a yes.
nonisolated struct Confirm: Equatable {
    var id: String
    var what: String
}

nonisolated struct CompletionAlert: Equatable, Decodable, Identifiable {
    var id: UUID
    var text: String
    var lang: Lang
}

/// What the Mac is doing: the state in "Phone protocol, version 1" (docs/ecosystem.md). Always complete.
nonisolated struct MacState: Equatable {
    enum Phase: String { case idle, thinking, acting, asking, confirming, paused, error }

    var seq = 0
    var phase = Phase.idle
    var label: String?
    var heard: String?
    var reply: String?
    var question: String?
    var confirm: Confirm?
    var speech: String?
    /// Of the reply, the question or the confirmation.
    var lang = Lang.en
    var auto = false
    var agentAlerts: [CompletionAlert] = []
    var agentAlertsReady = false

    var isWorking: Bool { phase != .idle && phase != .error }
}

nonisolated extension MacState: Decodable {
    private enum Key: CodingKey { case seq, phase, label, heard, reply, question, confirm, id, what, speech, lang, auto, agentAlerts, agentAlertsReady }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        seq = try fields.decode(Int.self, forKey: .seq)
        phase = Phase(rawValue: try fields.decode(String.self, forKey: .phase)) ?? .idle
        auto = (try? fields.decode(Bool.self, forKey: .auto)) ?? false
        agentAlerts = (try? fields.decode([CompletionAlert].self, forKey: .agentAlerts)) ?? []
        agentAlertsReady = (try? fields.decode(Bool.self, forKey: .agentAlertsReady)) ?? false
        label = fields.text(.label)
        heard = fields.text(.heard)
        reply = fields.text(.reply)
        question = fields.text(.question)
        speech = fields.id(.speech)
        lang = Lang(code: fields.text(.lang))
        if let asked = try? fields.nestedContainer(keyedBy: Key.self, forKey: .confirm), let id = asked.id(.id) {
            confirm = Confirm(id: id, what: asked.text(.what) ?? (lang == .zh ? "继续" : "Continue"))
        }
    }
}

nonisolated private extension KeyedDecodingContainer {
    func text(_ key: Key) -> String? {
        guard let text = try? decode(String.self, forKey: key).trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// Speech and confirmation ids become part of a request, so anything unexpected is dropped.
    func id(_ key: Key) -> String? { text(key).flatMap { $0.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) == nil ? nil : $0 } }
}

/// The Mac's answer to a request: `accepted`, `stopped`, `nothing` or `notYou`.
nonisolated struct Answer: Equatable, Decodable {
    var status: String
    var heard: String?
}

/// The link in the QR code on the Mac, as is, inside other text, or as `jarvis://pair?host=…&code=…` (`aurafall://` works too).
nonisolated struct PairingLink: Equatable {
    var host: String
    var code: String

    var ticket: String?

    /// Direct links identify the Mac by its public key. Web links require Tailscale HTTPS.
    init?(in text: String, debug: Bool = isDebugBuild) {
        if let match = text.firstMatch(of: /(?:aurafall|jarvis):\/\/pair\/?\?link=(endpoint[a-z0-9]{40,1000})&code=([A-Za-z0-9]{10})(?![A-Za-z0-9])/) {
            ticket = String(match.1)
            host = String(match.1.prefix(24))
            code = String(match.2)
            return
        }
        let web = /(https?):\/\/([^\/#?\s]+)\/?#pair=([A-Za-z0-9]{10})(?![A-Za-z0-9])/
        let app = /(aurafall|jarvis):\/\/pair\/?\?host=([^&\s]+)&code=([A-Za-z0-9]{10})(?![A-Za-z0-9])/
        guard let match = text.firstMatch(of: web)?.output ?? text.firstMatch(of: app)?.output else { return nil }
        host = match.2.lowercased()
        code = String(match.3)
        let isMac = match.1 != "http" && Self.isTailnet(host)
        if !isMac && !(debug && Self.isThisComputer(host)) { return nil }
    }

    static func isTailnet(_ host: String) -> Bool {
        host.wholeMatch(of: /([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+ts\.net/) != nil
    }

    static func address(of host: String) -> String { (isThisComputer(host) ? "http://" : "https://") + host }

    private static func isThisComputer(_ host: String) -> Bool { host.wholeMatch(of: /127\.0\.0\.1:\d{1,5}/) != nil }
}

#if DEBUG
nonisolated let isDebugBuild = true
#else
nonisolated let isDebugBuild = false
#endif

nonisolated private let yesChinese: Set = ["是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准"]
nonisolated private let noChinese: Set = ["不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "停", "停下", "停止", "停一下"]

/// True for a clear yes, false for a clear no, nil for everything else. The Mac uses the same words; a mere noise can be heard as "okay".
nonisolated func yesOrNo(_ heard: String?) -> Bool? {
    var words = (heard ?? "").lowercased().replacing("’", with: "'").replacing(/[^\p{L}\p{N}']+/, with: " ").trimmingCharacters(in: .whitespaces)
    if words.hasSuffix(" please") { words.removeLast(" please".count) }
    let chinese = words.replacing(" ", with: "")   // some speech recognition puts spaces between the characters
    if yesChinese.contains(chinese) || words.wholeMatch(of: /yes|(yes )?(go ahead|do it|send it|continue|confirm|approve)/) != nil { return true }
    let no = /no|nope|no thanks|no thank you|stop|(no )?(don't|don't do it|don't send it|cancel|cancel it|cancel that)/
    return noChinese.contains(chinese) || words.wholeMatch(of: no) != nil ? false : nil
}
