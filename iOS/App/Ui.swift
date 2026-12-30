import Foundation

/// Something the user has to know, with what they can do about it.
nonisolated struct Notice: Equatable {
    var text: String
    var unsent: Request?
    var needsMicrophone = false
}

/// Everything the screen, the Lock Screen and the Dynamic Island show.
nonisolated struct Ui: Equatable {
    var macName: String?   // nil until paired
    var isConnected = false
    var state: MacState?
    var handsFree = false
    var inConversation = false
    var isListening = false
    var isHearing = false   // the microphone is really on
    var isSending = false
    var isRetrying = false
    var isMacReady = true
    var isWaiting = false
    var isSpeaking = false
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
        if isRetrying { return (isMacReady ? String(localized: "No connection. Trying again") : String(localized: "Your Mac isn’t ready yet. Trying again"), nil) }
        if isSending { return (String(localized: "Sending"), nil) }
        if state?.confirm != nil { return (String(localized: "Needs your yes or no"), "questionmark.bubble.fill") }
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
        if handsFree && !isBusy { return .init(step: .listening, status: publicStatus) }
        guard isBusy else { return nil }
        let asks = state?.confirm != nil || state?.question != nil
        return .init(step: isListening ? .listening : asks && !isSending ? .asking : .working, status: publicStatus)
    }
}
