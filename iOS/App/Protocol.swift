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
    var secondsLeft: Int?   // goes ahead by itself then, unless the user says no
}

/// Something said while a request is still being worked on. It isn't the answer.
nonisolated struct Aside: Equatable {
    var id: String
    var text: String
    var speech: String?
    var lang = Lang.en
}

/// The hours in which nothing makes a sound by itself, in minutes since midnight.
nonisolated struct Quiet: Codable, Equatable {
    var from: Int
    var to: Int

    var isNow: Bool {
        let now = Calendar.current.dateComponents([.hour, .minute], from: .now)
        return contains((now.hour ?? 0) * 60 + (now.minute ?? 0))
    }

    func contains(_ minute: Int) -> Bool { from <= to ? (from..<to).contains(minute) : minute >= from || minute < to }
}

nonisolated struct CompletionAlert: Equatable, Codable, Identifiable {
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
    var aside: Aside?
    var quiet: Quiet?
    var isUnasked = false   // nobody asked for this reply

    var isWorking: Bool { phase != .idle && phase != .error }
}

nonisolated extension MacState: Decodable {
    private enum Key: CodingKey { case seq, phase, label, heard, reply, question, confirm, id, what, speech, lang, auto, agentAlerts, agentAlertsReady, secondsLeft, aside, quiet, from, to, unasked, text }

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
            confirm = Confirm(id: id, what: asked.text(.what) ?? (lang == .zh ? "继续" : "Continue"),
                              secondsLeft: (try? asked.decode(Int.self, forKey: .secondsLeft)).flatMap { $0 >= 0 ? $0 : nil })
        }
        if let said = try? fields.nestedContainer(keyedBy: Key.self, forKey: .aside), let id = said.id(.id), let text = said.text(.text) {
            aside = Aside(id: id, text: text, speech: said.id(.speech), lang: Lang(code: said.text(.lang)))
        }
        if let hours = try? fields.nestedContainer(keyedBy: Key.self, forKey: .quiet),
           let from = try? hours.decode(Int.self, forKey: .from), let to = try? hours.decode(Int.self, forKey: .to),
           (0..<1440).contains(from), (0..<1440).contains(to) { quiet = Quiet(from: from, to: to) }
        isUnasked = (try? fields.decode(Bool.self, forKey: .unasked)) ?? false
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

/// Whether the Mac can learn the owner's voice through this iPhone: `ready`, or `macFirst` if it doesn't know it at all yet.
nonisolated struct VoiceState: Equatable, Decodable {
    var status: String
    /// Whether the Mac only listens to its owner.
    var isUsed: Bool?
    var mandarin: Bool?
    var isKnown: Bool?
    var learning: Bool?
    var learnedRequests: Int?
}

/// What to read aloud, or `macFirst`. After the first `lessons` sentences come those that test the result.
nonisolated struct VoiceLessons: Equatable, Decodable {
    struct Sentence: Equatable, Decodable { var text: String }
    var status: String
    var id: String?
    var lessons: Int?
    var sentences: [Sentence]?
}

/// `ok`, or `again` because of `words` or `quiet`. For a test also whether the Mac knew the voice, and whether it would have `before`.
nonisolated struct ReadAloud: Equatable, Decodable {
    var status: String
    var why: String?
    var now: Bool?
    var before: Bool?
}

/// `ok`, `again` with the sentences to repeat, or `different` if it isn't the voice the Mac knows.
nonisolated struct VoiceLearned: Equatable, Decodable {
    var status: String
    var which: [Int]?
}

/// A setting's value goes back to the Mac in the form it came.
nonisolated enum ControlValue: Hashable, Decodable {
    case flag(Bool), number(Double), text(String)

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .text(try value.decode(String.self)) }
    }

    var json: Any {
        switch self {
        case .flag(let flag): flag
        case .number(let number): number
        case .text(let text): text
        }
    }
}

nonisolated struct ControlAction: Equatable, Decodable {
    private enum CodingKeys: String, CodingKey { case what = "do", on, title, ask, danger, owner, form, values, was }
    var what: String
    var on: ControlValue?
    var title: String
    /// To be asked first.
    var ask: String?
    var danger: Bool?
    var owner: String?
    /// The form to fill in first, and what it begins with.
    var form: String?
    var values: [String: ControlValue]?
    /// Goes back as it is: the Mac refuses if somebody has changed the same thing meanwhile.
    var was: String?
}

nonisolated struct ControlRow: Equatable, Decodable {
    enum Kind: String, Decodable { case toggle, choice, slider, time, text, info, note, item, button }
    struct Option: Equatable, Decodable { var value: ControlValue, title: String }
    var type: Kind
    var key: String?
    var title: String?
    var detail: String?
    var value: ControlValue?
    var enabled: Bool?
    /// Only the owner may change it: `always`, or only switch it `on`.
    var owner: String?
    var options: [Option]?
    var min: Double?
    var max: Double?
    var step: Double?
    var unit: String?
    var limit: Int?
    var hint: String?
    var badge: String?
    var actions: [ControlAction]?

    /// "80%", "1.2×"
    func shown(_ number: Double) -> String {
        if unit == "%" { return "\(Int((number * 100).rounded()))%" }
        return number.formatted(.number.precision(.fractionLength(0 ... 2)).grouping(.never)) + (unit ?? "")
    }

    /// The nearest step, without the crumbs of adding up fractions.
    func snapped(_ number: Double) -> Double {
        let low = min ?? 0, high = Swift.max(max ?? 1, low), step = step ?? 0
        let near = step <= 0 ? number : ((low + ((number - low) / step).rounded() * step) * 1_000).rounded() / 1_000
        return Swift.min(Swift.max(near, low), high)
    }
}

/// Without a value if only a newer app can show it.
nonisolated private struct Known<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: any Decoder) { value = try? Value(from: decoder) }
}

nonisolated struct ControlSection: Equatable, Decodable {
    private enum CodingKeys: CodingKey { case title, note, rows }
    var title: String?
    var note: String?
    var rows: [ControlRow]

    /// Leaves out what only a newer app can show.
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        note = try fields.decodeIfPresent(String.self, forKey: .note)
        rows = try fields.decode([Known<ControlRow>].self, forKey: .rows).compactMap(\.value)
    }
}

nonisolated struct ControlPage: Equatable, Decodable, Identifiable {
    var id: String
    var title: String
    var detail: String?
    var sections: [ControlSection]
}

/// What the Mac needs to know before it does something.
nonisolated struct ControlForm: Equatable, Decodable {
    struct Field: Equatable, Decodable {
        /// `moment` is a date in seconds, `time` the minutes since midnight.
        enum Kind: String, Decodable { case choice, moment, time, lines, text, toggle, number }
        var key: String
        var type: Kind
        var title: String
        var hint: String?
        var note: String?
        var limit: Int?
        var options: [ControlRow.Option]?
        /// Only asked for while each of these has one of its values.
        var when: [String: [ControlValue]]?

        func isShown(_ values: [String: ControlValue]) -> Bool {
            (when ?? [:]).allSatisfy { $1.contains(values[$0] ?? .flag(false)) }
        }
    }
    var title: String
    var save: String
    var note: String?
    var fields: [Field]
}

/// A higher `seq` is newer.
nonisolated struct MacSettings: Equatable, Decodable {
    private enum CodingKeys: CodingKey { case pages, forms, seq, tag }
    var pages: [ControlPage]
    var forms: [String: ControlForm]
    var seq: Int
    var tag: String

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        pages = try fields.decode([ControlPage].self, forKey: .pages)
        forms = try (fields.decodeIfPresent([String: Known<ControlForm>].self, forKey: .forms) ?? [:]).compactMapValues(\.value)
        seq = try fields.decode(Int.self, forKey: .seq)
        tag = try fields.decode(String.self, forKey: .tag)
    }
}

/// `ok`, `refused`, `ask` if the Mac wants a yes first, or `owner` if only the owner may do that.
nonisolated struct ControlAnswer: Equatable, Decodable {
    var status: String
    var message: String?
    var page: MacSettings?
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
