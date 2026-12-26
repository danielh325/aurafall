import Foundation

/// A chat with an AI, as in the ChatGPT and Claude apps and sites or Claude Code in a terminal. Answers take a moment to come.
struct PretendChat {
    static let secondsToAnswer = 2.5
    var draft = ""
    private(set) var asked: [(text: String, at: Date)] = [], stops = 0, clears = 0, approvals = 0
    /// Claude Code asking whether it may edit a file; Return picks Yes.
    var wantsPermission = false

    init(asked: [String] = [], ago: Double = 60, wantsPermission: Bool = false) {
        self.asked = asked.map { ($0, Date() - ago) }
        self.wantsPermission = wantsPermission
    }

    var isBusy: Bool { !wantsPermission && asked.last.map { Date().timeIntervalSince($0.at) < Self.secondsToAnswer } ?? false }
    var lastAnswer: String? { asked.last { Date().timeIntervalSince($0.at) >= Self.secondsToAnswer }.map { Self.answer($0.text) } }

    mutating func type(_ text: String) {
        draft += text
        if wantsPermission, ["1", "2"].contains(draft) { send() }   // the menu takes a digit at once
    }
    mutating func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if wantsPermission { (wantsPermission, approvals) = (false, approvals + (text.hasPrefix("3") || text.lowercased().hasPrefix("no") ? 0 : 1)); return }
        if text == "/clear" { clear(); clears += 1; return }
        if !text.isEmpty { asked.append((text, Date())) }
    }
    mutating func clear() { (asked, draft) = ([], "") }
    mutating func stop() {
        if wantsPermission { wantsPermission = false; return }
        guard isBusy, let last = asked.popLast() else { draft = ""; return }
        asked.append((last.text, .distantPast))
        stops += 1
    }

    func lines(you: String, them: String) -> [String] {
        asked.enumerated().flatMap { i, a in
            [you + a.text, Date().timeIntervalSince(a.at) >= Self.secondsToAnswer ? them + (a.at == .distantPast ? "Interrupted by user" : Self.answer(a.text)) : "\(them)…"]
        }
    }

    static func answer(_ question: String) -> String {
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        if has("rebase") { return "Merge keeps both histories and adds a merge commit. Rebase replays your commits on top of the other branch, so the history stays straight." }
        if has("postgres", "sqlite") { return "For a small app start with SQLite: it is one file and needs no server. Move to Postgres when several servers write at once." }
        if has("name") { return "1. Streakly 2. Habitat 3. Daywise" }
        if has("cart", "quantity", "total", "expected") { return "total() adds each price once. Multiply it by the quantity: s + i.price * i.qty in lib/cart.ts." }
        return "Done."
    }
}
