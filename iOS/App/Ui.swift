import Foundation

/// Something the user has to know, with what they can do about it.
nonisolated struct Notice: Equatable {
    var text: String
    var unsent: Request?
    var needsSettings = false
}

/// How hands-free has worked since it was last turned on.
nonisolated struct Tally: Codable, Equatable {
    var seconds: TimeInterval = 0
    var greetings = 0, unanswered = 0
}

/// Everything the screen, the Lock Screen and the Dynamic Island show.
nonisolated struct Ui: Equatable {
    var macName: String?   // nil until paired
    var isConnected = false
    var state: MacState?
    var handsFree = false
    var pausedForCall = false
    var inConversation = false
    var isListening = false
    var isHearing = false   // the microphone is really on
    var isSending = false
    var isRetrying = false
    var isMacReady = true
    var isWaiting = false
    var isSpeaking = false
    var saying: Saying?
    var notice: Notice?
    var canRepeat = false

    /// Only then does the app go on when it isn't open.
    var isBusy: Bool { isListening || isSending || isWaiting || isSpeaking }
    var canStop: Bool { isBusy || state?.isWorking == true }
    /// Nothing has been said yet.
    var isEmpty: Bool { !handsFree && state?.heard == nil && state?.question == nil && state?.reply == nil && state?.confirm == nil && notice == nil }

    var status: String { describe(state?.label).text }
    /// Goes with the status. Nil while something takes its time.
    var symbol: String? { describe(state?.label).symbol }
    /// Says nothing about what was asked.
    var publicStatus: String { describe(nil).text }
    /// Nothing is going on, and nothing is in the way.
    var isReady: Bool { !handsFree && isConnected && !canStop && state?.phase != .error && notReady == nil }
    /// Why an idle Mac can't do much, e.g. because it's locked.
    private var notReady: String? { state?.label.flatMap { ["Ready", "就绪"].contains($0) ? nil : $0 } }

    private func describe(_ label: String?) -> (text: String, symbol: String?) {
        if isListening { return (String(localized: "Listening"), "waveform") }
        if pausedForCall && !isBusy { return (String(localized: "Hands-free paused"), "mic.slash") }
        if isRetrying { return (isMacReady ? String(localized: "No connection. Trying again") : String(localized: "Your Mac isn’t ready yet. Trying again"), nil) }
        if isSending { return (String(localized: "Sending"), nil) }
        if let confirm = state?.confirm {
            return confirm.secondsLeft == nil ? (String(localized: "Needs your yes or no"), "questionmark.bubble.fill") : (String(localized: "Pending"), nil)
        }
        if state?.question != nil { return (String(localized: "Has a question for you"), "questionmark.bubble.fill") }
        if state?.phase == .error { return (label ?? String(localized: "Something went wrong"), "exclamationmark.triangle.fill") }
        if state?.phase == .thinking || state?.phase == .acting { return (String(localized: "Pending"), nil) }
        if state?.isWorking == true { return (label ?? String(localized: "Working"), nil) }
        if isSpeaking { return (String(localized: "Speaking"), "speaker.wave.2.fill") }
        if !isConnected { return (isMacReady ? String(localized: "Looking for your Mac") : String(localized: "Aurafall isn’t open on your Mac"), nil) }
        if isWaiting { return (String(localized: "Pending"), nil) }
        if handsFree { return (inConversation ? String(localized: "Listening") : String(localized: "Say “Hi Jarvis”"), "waveform") }
        return (label == nil ? String(localized: "Ready") : notReady ?? String(localized: "Ready"), "info.circle.fill")
    }

    /// Nil if there is nothing to follow.
    var activity: TalkActivity.ContentState? {
        guard isBusy || handsFree || pausedForCall else { return nil }
        let step: TalkActivity.ContentState.Step
        if isListening { step = .listening }
        else if pausedForCall && !isBusy { step = .paused }
        else if isRetrying || (!isConnected && !isSpeaking && !isSending) { step = .reconnecting }
        else if isSending { step = .working }
        else if let confirm = state?.confirm { step = confirm.secondsLeft == nil ? .approval : .working }
        else if state?.question != nil { step = .asking }
        else if isSpeaking { step = .speaking }
        else if isWaiting || state?.isWorking == true { step = .working }
        else { step = inConversation ? .conversation : .standby }
        let text: String = switch step {
        case .approval: String(localized: "Open Jarvis to review")
        case .reconnecting: String(localized: "Reconnecting to Mac")
        case .speaking: String(localized: "Speaking")
        default: publicStatus
        }
        return .init(step: step, status: text, canEndHandsFree: handsFree || pausedForCall)
    }
}

/// What to send if the return key was pressed. It says Send, but in a field that grows it makes a new line where the cursor is, and iOS
/// may correct the word before it in the same moment. Pasted text waits, because there may be more to say about it.
nonisolated func sentByReturn(_ old: String, _ new: String) -> String? {
    let same = zip(old, new).prefix { $0 == $1 }.count, word = new.dropFirst(same).prefix { !$0.isNewline }
    let end = same + word.count, rest = new.dropFirst(end + 1), before = old.dropFirst(same)
    guard end < new.count, before.hasSuffix(rest), !before.dropLast(rest.count).contains(where: \.isNewline),
          word.isEmpty || !old.isEmpty && !word.contains(" ") else { return nil }
    return String(new.prefix(end) + rest)
}

func saved<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
func save(_ value: some Encodable, as key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }
