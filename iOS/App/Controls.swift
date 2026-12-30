import Foundation
import Observation

/// The Mac's settings as it describes them. This iPhone only draws them, so a new setting on the Mac needs no new app.
@Observable final class Controls {
    enum Change {
        case set(String, ControlValue), act(ControlAction)

        var fields: [String: Any] {
            switch self {
            case .set(let key, let value): return ["set": [key: value.json]]
            case .act(let action):
                var fields: [String: Any] = ["do": action.what]
                fields["on"] = action.on?.json
                fields["values"] = action.values?.mapValues(\.json)
                fields["was"] = action.was
                return fields
            }
        }
    }

    /// The Mac wants a yes before it does this.
    struct Question {
        var text: String
        fileprivate var change: Change, needsOwner: Bool
    }

    /// A form that is open until the Mac has taken it.
    struct Draft: Identifiable {
        let id = UUID()
        fileprivate let action: ControlAction   // with what the form began with
        let form: ControlForm
        fileprivate(set) var values: [String: ControlValue]
        /// Why the Mac didn't take it.
        fileprivate(set) var problem: String?

        var isChanged: Bool { values != action.values }
    }

    /// How long things take. Tests can't wait that long.
    nonisolated struct Pace {
        var answer = 45.0, retry = 0.5   // the Mac may have to look at a page or an app for a new task
        var owner = 60.0   // so long the owner isn't asked for again
    }

    private static let unanswered = String(localized: "Your Mac didn’t answer. Look here again to see whether it was changed.")

    private(set) var settings: MacSettings?
    private(set) var isOffline = false
    private(set) var isTooOld = false
    private(set) var isBusy = false
    /// What became of the last change, if there is something to say.
    private(set) var message: String?
    private(set) var question: Question?
    private(set) var draft: Draft?
    /// Shown at once, but only kept if the Mac made the change.
    private var wishes: [String: ControlValue] = [:]
    private var tag: String?
    private var ownerUntil = -Double.infinity

    private let mac: Mac, pace: Pace, language: String
    /// Nil if the owner of this iPhone holds it, otherwise why that isn't certain, or "" if they changed their mind.
    private let owner: () async -> String?

    init(_ mac: Mac, pace: Pace = Pace(), language: String = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh" : "en", owner: @escaping () async -> String?) {
        (self.mac, self.pace, self.language, self.owner) = (mac, pace, language, owner)
    }

    var canChange: Bool { settings != nil && !isOffline && !isTooOld && !isBusy }

    func value(of row: ControlRow) -> ControlValue? { row.key.flatMap { wishes[$0] } ?? row.value }

    /// Keeps up with the Mac until the task is cancelled.
    func follow() async {
        var wait = pace.retry
        while !Task.isCancelled {
            do {
                let asked = tag
                if let new = try await mac.settings(unlike: asked, language: language) {
                    // An answer that a change has overtaken. Asking for everything also helps if the Mac's clock was set back.
                    if asked != nil, let settings, new.seq <= settings.seq { tag = nil } else { show(new) }
                }
                (isOffline, isTooOld, wait) = (false, false, pace.retry)
            } catch let no as Refused where no.status == 404 {
                isTooOld = true
                return
            } catch {
                if Task.isCancelled { return }
                (tag, isOffline) = (nil, true)
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 8)
            }
        }
    }

    func set(_ row: ControlRow, to value: ControlValue) {
        guard let key = row.key, value != self.value(of: row) else { return }
        send(.set(key, value), needsOwner: row.owner == "on" ? value == .flag(true) : row.owner != nil)
    }

    /// Opens its form first, if it has one.
    func act(_ action: ControlAction) {
        guard let name = action.form else { return send(.act(action), needsOwner: action.owner != nil) }
        guard canChange, let form = settings?.forms[name] else { return }
        var action = action, values = action.values ?? [:]
        // A time always shows something, so that has to be what the Mac gets.
        for field in form.fields where values[field.key] == nil {
            if field.type == .moment { values[field.key] = .number((Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 + 3_600) }
            if field.type == .time { values[field.key] = .number(9 * 60) }
        }
        action.values = values
        (draft, message) = (Draft(action: action, form: form, values: values), nil)
    }

    func fill(_ key: String, with value: ControlValue?) {
        draft?.values[key] = value
        draft?.problem = nil
    }

    func save() {
        guard let draft else { return }
        var action = draft.action
        action.values = draft.values
        send(.act(action), needsOwner: action.owner != nil)
    }

    func close() { draft = nil }

    func answer(_ isYes: Bool) {
        guard let asked = question else { return }
        question = nil
        if isYes { send(asked.change, needsOwner: asked.needsOwner, isSure: true) }
    }

    /// Whoever opens the page next has to show again that they are the owner.
    func leave() { (ownerUntil, message, question) = (-.infinity, nil, nil) }

    private func show(_ new: MacSettings) { (settings, tag) = (new, new.tag) }

    private func send(_ change: Change, needsOwner: Bool, isSure: Bool = false) {
        guard canChange else { return }
        isBusy = true
        tell(nil)
        if case .set(let key, let value) = change { wishes[key] = value }
        Task {
            await carryOut(change, needsOwner: needsOwner, isSure: isSure)
            (isBusy, wishes) = (false, [:])
        }
    }

    /// Where it can be seen: an open form hides the page.
    private func tell(_ text: String?) {
        if draft == nil { message = text } else { draft?.problem = text }
    }

    private func carryOut(_ change: Change, needsOwner: Bool, isSure: Bool) async {
        var needsOwner = needsOwner
        for _ in 0 ..< 2 {
            if needsOwner, let why = await notOwner() {
                tell(why.isEmpty ? nil : why)
                return
            }
            var fields = change.fields
            if needsOwner { fields["owner"] = true }
            if isSure { fields["sure"] = true }
            let id = UUID().uuidString   // the same for every try, so that nothing happens twice
            let answer: ControlAnswer?
            do {
                answer = try await untilAnswered(within: pace.answer, pause: { try? await Task.sleep(for: .seconds($0)) }) {
                    try await self.mac.change(fields, id: id, language: self.language, within: $0)
                }
            } catch let no as Refused {
                tell(no.message)
                return
            } catch { answer = nil }
            if let page = answer?.page, page.seq > settings?.seq ?? 0 { show(page) }
            switch answer?.status {
            case "owner" where !needsOwner: needsOwner = true   // the Mac is stricter than its page said
            case "ask":
                question = Question(text: answer?.message ?? "", change: change, needsOwner: needsOwner)
                return
            case "ok", "refused":
                if answer?.status == "ok" { draft = nil }
                tell(answer?.message)
                return
            default:
                tell(Self.unanswered)
                return
            }
        }
    }

    private func notOwner() async -> String? {
        if uptime() < ownerUntil { return nil }
        if let why = await owner() { return why }
        ownerUntil = uptime() + pace.owner
        return nil
    }
}
