/// Something to say aloud: the Mac's recording of it if there is one, otherwise the phone's own voice.
nonisolated struct Line: Equatable {
    var text: String
    var speech: String?
    var lang = Lang.en
}

/// Decides what to say as the Mac's state changes. The Mac only tells a phone what is about that phone's own requests.
nonisolated struct Narrator {
    /// A request from this phone still needs its reply.
    private(set) var isWaiting = false
    private var last: MacState?
    private var before: MacState?
    private var hasStarted = false
    private var heard: String?
    private var saidText: String?
    private var saidSpeech: String?
    private var saidConfirm: String?
    private var saidAside: String?
    private var mayRepeat = false   // the reply to a new request can be the same words again

    /// Call just before sending: what the Mac says until then is about something older.
    mutating func sent() {
        before = last
        hasStarted = false
        heard = nil
        mayRepeat = last?.question == nil
        isWaiting = true
    }

    /// The Mac took the request and understood `heard`. Without an older state to compare with, the last one may already hold the reply.
    mutating func accepted(_ heard: String?) -> Line? {
        self.heard = heard
        return before == nil ? last.flatMap { next($0) } : nil
    }

    mutating func giveUp() {
        isWaiting = false
        mayRepeat = false
    }

    mutating func next(_ state: MacState) -> Line? {
        let isFirst = last == nil
        last = state
        if state.isWorking { hasStarted = true }
        if isWaiting && !isAboutRequest(state) { return nil }
        if !isWaiting && isFirst {   // from before the app was opened
            remember(state)
            return nil
        }
        let speech = state.speech == saidSpeech ? nil : state.speech
        let confirm = state.confirm?.id == saidConfirm || state.confirm?.secondsLeft != nil ? nil : state.confirm   // a countdown is silent
        let text = text(of: state)
        if text == nil { saidText = nil }   // the Mac has moved on, so the same words again are news
        let isNewText = state.speech == nil && text != nil && (mayRepeat ? !state.isWorking || text != before?.reply : text != saidText)
        if !state.isWorking { isWaiting = false }
        if confirm == nil && speech == nil && !isNewText { return nil }
        remember(state)
        mayRepeat = false
        // The label of an error is the only thing said that isn't in the state's language.
        let lang = confirm == nil && state.question == nil && state.reply == nil ? Lang.written(text ?? "") : state.lang
        return Line(text: confirm.map { Self.ask($0, state.lang) } ?? text ?? "", speech: speech, lang: lang)
    }

    /// Said once, and only while the reply is still to come.
    mutating func meanwhile(_ state: MacState) -> Line? {
        guard isWaiting, let aside = state.aside, aside.id != saidAside else { return nil }
        saidAside = aside.id
        return Line(text: aside.text, speech: aside.speech, lang: aside.lang)
    }

    private func isAboutRequest(_ state: MacState) -> Bool {
        if hasStarted || (heard != nil && state.heard == heard) { return true }
        guard let before else { return false }
        return state.reply != before.reply || state.speech != before.speech || state.heard != before.heard
    }

    private func text(of state: MacState) -> String? { state.question ?? state.reply ?? (isWaiting && state.phase == .error ? state.label : nil) }

    private mutating func remember(_ state: MacState) {
        saidText = text(of: state)
        saidSpeech = state.speech ?? saidSpeech
        if let confirm = state.confirm, confirm.secondsLeft == nil { saidConfirm = confirm.id }
    }

    /// In the Mac's language, not the phone's, so that one voice can say all of it.
    static func question(_ confirm: Confirm, _ lang: Lang) -> String {
        var what = confirm.what
        while what.last == "." || what.last == "。" { what.removeLast() }
        return what + (lang == .zh ? "？" : "?")
    }

    static func ask(_ confirm: Confirm, _ lang: Lang) -> String { question(confirm, lang) + (lang == .zh ? "请说“可以”或“取消”。" : " Say yes or no.") }
}
