import SwiftUI

/// The same outcome told twice: as it is without anything taught, and with it.
@MainActor
enum ReplyPreview {
    struct Example: Identifiable, Equatable { let id: Int; let title: String; let outcome: RuleKey.Outcome }
    static let examples = [Example(id: 6, title: "A task fails", outcome: .failed), Example(id: 2, title: "A task is done", outcome: .done), Example(id: 5, title: "You ask a question", outcome: .question), Example(id: 1, title: "Something quick", outcome: .quick)]

    /// Both get exactly the same facts. `taught`: with what counts for this case.
    static func prompt(_ example: Example, taught: Bool) -> String {
        let situation = Situation.with(example.id)!, note = taught ? TeachRules.shared.guidance(for: situation.request, outcome: example.outcome).note : nil
        return """
        You are a voice assistant on the user's Mac and have just done what they asked. Reply in plain text that is read aloud, the way a person would say it: what you did and how it turned out, in one short sentence, \
        or two if the task had several parts. If they want to hear nothing, reply only: …\(note == nil ? "" : "\n\n\(TeachRules.explanation)")

        Asked: \(situation.request)
        What happened: \(situation.facts)\(note.map { "\n\n\($0)" } ?? "")

        Reply with only what you say to them.
        """
    }
    static func replies(_ example: Example, ask: @escaping (String) async throws -> String = Teaching.askClaude) async throws -> (usual: String, taught: String) {
        async let usual = ask(prompt(example, taught: false))
        async let taught = ask(prompt(example, taught: true))
        return (try await usual.plainText, try await taught.plainText)
    }
}

struct TryReplies: View {
    @Environment(\.dismiss) private var dismiss
    @State private var example = ReplyPreview.examples[0]
    @State private var replies: (usual: String, taught: String)?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        let situation = Situation.with(example.id)!
        Form {
            Section {
                Picker("Example", selection: Binding { example.id } set: { id in example = ReplyPreview.examples.first { $0.id == id }!; (replies, problem) = (nil, nil); work?.cancel(); work = nil }) {
                    ForEach(ReplyPreview.examples) { Text(Interface.text($0.title)).tag($0.id) }
                }
                LabeledContent("You", value: "“\(Interface.text(situation.request))”")
                LabeledContent("What happened", value: Interface.text(situation.facts))
            }
            Section {
                if let replies {
                    card("As usual", replies.usual)
                    card("With your preferences", replies.taught)
                } else {
                    HStack {
                        Button("Compare", action: compare).buttonStyle(.glassProminent).disabled(work != nil)
                        if work != nil { ProgressView().controlSize(.small) }
                    }
                }
                if let problem { Text(Interface.text(problem)).foregroundStyle(.red) }
            } footer: { Hint("Your AI writes both from the same facts. Nothing is carried out.") }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).buttonStyle(.glass).frame(width: 480).frame(minHeight: 340, idealHeight: 420)
        .onDisappear { work?.cancel(); Speaker.shared.stop() }
    }

    private func card(_ title: LocalizedStringKey, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(text.isWordless ? tr("Says nothing") : text).italic(text.isWordless).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer()
            if !text.isWordless { Button { Speaker.shared.say(text, here: true) } label: { Image(systemName: "play.fill") }.accessibilityLabel(Text("Play: ") + Text(title)) }
        }
    }

    private func compare() {
        (problem, work) = (nil, Task {
            defer { work = nil }
            do { let both = try await ReplyPreview.replies(example); if !Task.isCancelled { replies = both } } catch {
                if !Task.isCancelled { problem = tr("Couldn't get the replies: \((error as? ToolError)?.message ?? error.localizedDescription)") }
            }
        })
    }
}

/// What would happen, worked out by the same code that does it, on a browser that is only pretended.
@MainActor
enum ActionPreview {
    enum State: String, CaseIterable, Identifiable {
        case otherWindow = "One is open in another window", none = "None is open", several = "Several are open, in two windows", blocked = "The tabs can't be checked"
        var id: Self { self }
    }

    /// The page a request is about, if it names a site.
    static func page(for request: String) -> URL? {
        guard let name = RuleKey.sites(request).max(by: { $0.count < $1.count }) else { return nil }
        if name == "instagram", RuleKey.topics(request).contains("message") { return URL(string: "https://www.instagram.com/direct/inbox/") }
        return URL(string: RuleKey.known[name] ?? "https://\(name)")
    }

    static func steps(for request: String, _ state: State) -> [String] {
        let rules = TeachRules.shared, others = rules.matches(.act, request).filter(\.isAbout).map(\.rule)
        let told = others.isEmpty ? [] : [tr("Your AI gets along with it: ") + others.prefix(TeachRules.mostRules).map { "“\($0.text)”" }.joined(separator: " ")]
        guard let url = page(for: request) else { return told.isEmpty ? [tr("No rule is about this, so it is done as usual.")] : told + [tr("It decides how to follow that. This preview can't show it.")] }
        let site = TabReuse.name(of: url)
        guard let choice = rules.tab(for: url, in: nil, request: request) else { return [tr("No rule is about tabs here."), tr("Open \(site), in a new tab as usual.")] + told }
        switch choice {
        case .disagree(let one, let other): return [tr("Two rules disagree: “\(one.text)” and “\(other.text)”"), tr("Ask you which one counts this time.")] + told
        case .wish(.new, let rule, _): return [because(rule), tr("Open \(site) in a new tab.")] + told
        case .wish(.reuse, let rule, let named):
            let check = tr("Look at the tabs that are open in your browser.")
            if state == .blocked { return [because(rule), check, tr("That isn't possible, so tell you why and ask whether to open a new tab."), tr("Only after your yes, open \(site) in a new tab.")] + told }
            var steps = [because(rule), check]
            switch TabReuse.plan(for: url, among: tabs(state, url), namesSite: named, prefersInbox: RuleKey(rule).topics.contains("message")) {
            case .open: steps.append(tr("None fits, so open \(site) in a new tab."))
            case .reuse(let tab, let goesThere):
                steps.append(tr("Go to the \(site) tab in window \(tab.window), and make sure it is the right one."))
                if goesThere { steps.append(tr("Open the page you asked for in that tab.")) }
                steps.append(tr("If the tab is gone by then: look once more, then open a new one."))
            case .ask(let several): steps.append(tr("\(several.count) fit, in different windows that may be two accounts, so ask you which one."))
            }
            return steps + told + [tr("Before anything is sent it asks as set in Confirmations.")]
        }
    }
    private static func because(_ rule: TeachRule) -> String { tr("Your rule: “\(Interface.rule(rule))”") }

    private static func tabs(_ state: State, _ url: URL) -> [TabReuse.Tab] {
        let other = TabReuse.Tab(window: 1, index: 1, isActive: true, title: "News", url: "https://news.example.com/")
        switch state {
        case .otherWindow: return [other, .init(window: 2, index: 3, title: "Example", url: url.absoluteString)]
        case .several: return [other, .init(window: 1, index: 2, title: "Example", url: url.absoluteString), .init(window: 2, index: 1, title: "Example", url: url.absoluteString)]
        case .none, .blocked: return [other]
        }
    }
}

struct TryActions: View {
    @Environment(\.dismiss) private var dismiss
    @State private var request = "Check my Instagram DMs"
    @State private var state = ActionPreview.State.otherWindow

    var body: some View {
        Form {
            Section {
                TextField("You ask", text: $request)
                Picker("Matching tabs", selection: $state) { ForEach(ActionPreview.State.allCases) { Text(Interface.text($0.rawValue)).tag($0) } }
            }
            Section {
                ForEach(Array(ActionPreview.steps(for: request, state).enumerated()), id: \.offset) { n, step in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(n + 1)").font(.caption.weight(.bold)).foregroundStyle(Brand.coral).monospacedDigit()
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: { Text("What would happen") } footer: { Hint("Only a preview. No tab is opened or changed.") }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).buttonStyle(.glass).frame(width: 520).frame(minHeight: 360, idealHeight: 440)
    }
}
