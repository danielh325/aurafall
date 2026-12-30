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

/// Which rules would go along with a request, found by the same code that does it.
@MainActor
enum ActionPreview {
    static func steps(for request: String) -> [String] {
        let rules = TeachRules.shared.matches(.act, request).filter(\.isAbout).prefix(TeachRules.mostRules).map(\.rule)
        guard !rules.isEmpty else { return [tr("No rule is about this, so it is done as usual.")] }
        return [tr("Your AI gets along with it: ") + rules.map { "“\($0.text)”" }.joined(separator: " "), tr("It decides how to follow that. This preview can't show it."), tr("Before anything is sent it asks as set in Confirmations.")]
    }
}

struct TryActions: View {
    @Environment(\.dismiss) private var dismiss
    @State private var request = ""

    var body: some View {
        Form {
            Section {
                TextField("You ask", text: $request, prompt: Text("Find the invoice from May"))
            }
            Section {
                ForEach(Array(ActionPreview.steps(for: request).enumerated()), id: \.offset) { n, step in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(n + 1)").font(.caption.weight(.bold)).foregroundStyle(Brand.coral).monospacedDigit()
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: { Text("What would happen") } footer: { Hint("Only a preview. Nothing is carried out.") }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).buttonStyle(.glass).frame(width: 520).frame(minHeight: 360, idealHeight: 440)
    }
}
