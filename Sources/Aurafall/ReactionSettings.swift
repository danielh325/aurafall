import SwiftUI

/// The part of Settings › Teach about learning from reactions: each one with the request it is about and what was learned from it.
struct ReactionSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var log = ReactionLog.shared
    @State private var shown = 10
    @State private var isDeleting = false
    @State private var draft: RuleDraft?

    var body: some View {
        Section {
            Toggle("Learn from my reactions", isOn: $settings.logReactions).onChange(of: settings.logReactions) { log.applySetting() }
            if let problem = log.problem { Text(Interface.text(problem)).foregroundStyle(.red) }
            if let troubles = log.troubles { LabeledContent("Corrected, stopped or repeated", value: tr("\(troubles) of 100 requests")) }
            if !log.entries.isEmpty || !log.lessons.isEmpty || log.problem != nil {
                Button("Forget all feedback", role: .destructive) { isDeleting = true }
                    .confirmationDialog("Forget all your feedback and what was learned from it?", isPresented: $isDeleting) {
                        Button("Forget", role: .destructive) { log.deleteAll(); log.applySetting() }
                    }
            }
        } header: { Text("Your feedback") } footer: {
            Hint("Say “perfect”, “too much” or “no, I meant Chrome” after a reply.",
                 more: "\(AppName.current) remembers what follows from it, and what it learned goes to Claude with your requests. It never changes what \(AppName.current) asks you first. Feedback is encrypted and stays on this Mac for \(Int(ReactionLog.daysKept)) days, what was learned until you undo it. Requests without feedback are only counted.")
        }
        if settings.logReactions { lengthSection }
        let known = log.lessons.filter { !$0.isOff && $0.rule == nil }   // the others are among the rules
        if !known.isEmpty {
            Section("What it learned from you") {
                ForEach(known.reversed()) { lesson in
                    HStack(alignment: .firstTextBaseline) {
                        Text(lesson.text).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Make it a rule…") { draft = RuleDraft(rule: TeachMove.rule(for: .lesson(lesson)), source: .lesson(lesson)) }.buttonStyle(.borderless).accessibilityLabel("Make it a rule: \(lesson.text)")
                        Button("Forget") { log.forget(lesson) }.buttonStyle(.borderless).accessibilityLabel("Forget: \(lesson.text)")
                    }
                }
            }
            .sheet(item: $draft) { RuleForm(draft: $0) }
        }
        if !log.entries.isEmpty {
            Section("Your feedback, newest first") {
                ForEach(log.entries.suffix(shown).reversed()) { card($0) }
                if log.entries.count > shown { Button("Show more") { shown += 20 } }
            }
        }
    }

    private var lengthSection: some View {
        Section {
            Toggle("Try other lengths", isOn: $settings.learnReplyLength)
            if settings.learnReplyLength, ReplyLength.shared.isTold {
                Hint("You have told it how long replies should be, so it follows that.")
            } else if settings.learnReplyLength {
                ForEach(ReplyLength.Situation.allCases, id: \.self) { situation in
                    LabeledContent(situation == .task ? tr("After doing something") : tr("Answers to questions"), value: Self.describe(situation))
                }
                Button("Start again") { ReplyLength.shared.startAgain() }.help("Forget what it learned about length. Your feedback stays in the list below")
            }
        } header: { Text("How long replies are") } footer: {
            Hint("Say “too long”, “too short” or “perfect”, and it learns what you like.",
                 more: "About 1 in 10 replies is shorter or fuller than usual. Two clear words are enough to change it. If you tell it how long replies should be, it does that and tries nothing. It never changes what is done or when it asks first.")
        }
    }

    static func describe(_ situation: ReplyLength.Situation) -> String {
        let learner = ReplyLength.shared, count = learner.reactions(situation)
        let name = switch learner.preferred(situation) { case .short: tr("Short"); case .normal: tr("As usual"); case .detailed: tr("Fuller") }
        let result: String? = switch learner.comparison(situation) {
        case .tooEarly(let learned, let before): tr("too early to tell if it's better: \(learned) of \(ReplyLength.enough[.learned]!) replies, \(before) of \(ReplyLength.enough[.before]!) the old way")
        case .better: tr("you complain less than before")
        case .worse: tr("no better than before")
        case .noDifference: tr("no clear difference yet")
        case nil: nil
        }
        return ([name, count == 1 ? tr("1 reaction") : tr("\(count) reactions")] + [result].compactMap { $0 }).joined(separator: " · ")
    }

    private func card(_ entry: ReactionLog.Entry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text([entry.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: settings.ownLanguage.locale)), entry.from == "phone" ? tr("phone") : "Mac"].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { log.delete(entry.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete this and what was learned from it").accessibilityLabel("Delete this feedback")
            }
            line(tr("You asked"), "“\(entry.request)”")
            if !entry.apps.isEmpty { line(tr("\(AppName.current) did"), tr("Opened \(Self.unique(entry.apps).joined(separator: ", "))")) }
            ForEach(entry.said.indices, id: \.self) { n in
                let said = entry.said[n]
                line(tr("You said"), "“\(said.words)”")
                line(tr("Learned"), Interface.text(Self.learned(said, log.lesson(said), teachesLength: log.teachesLength(said))), isStrong: said.isValid && said.isUndone != true)
                HStack(spacing: 14) {
                    Spacer()
                    if Self.canUndo(said, log.lesson(said)) { Button(said.isUndone == true ? tr("Remember it") : tr("Undo")) { log.remember(entry.id, n, said.isUndone == true) }.help("Whether to remember this for next time") }
                    Button(said.isRight == false ? tr("It was right") : tr("Wrong?")) { log.judge(entry.id, n, isRight: said.isRight == false) }.help("That isn't what you meant, so it won't count")
                }
                .buttonStyle(.borderless).font(.callout)
            }
        }
        .padding(.vertical, 3)
    }

    private func line(_ title: String, _ text: String, isStrong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(text).fontWeight(isStrong ? .medium : .regular).lineLimit(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private static func unique(_ apps: [String]) -> [String] { apps.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    static func canUndo(_ said: ReactionLog.Said, _ lesson: ReactionLog.Lesson?) -> Bool { said.isValid && (lesson != nil || said.reaction.kind == .manner) }

    /// In plain words, and never more than what really follows.
    static func learned(_ said: ReactionLog.Said, _ lesson: ReactionLog.Lesson?, teachesLength: Bool = false) -> String {
        if said.isRight == false { return "Nothing. You said this was misunderstood." }
        if said.isUndone == true { return "Nothing. You undid this." }
        if let lesson { return lesson.text }
        guard said.counts else { return "Nothing, as it wasn't clear enough." }
        return switch said.reaction.kind {
        case .praise: "Keep doing it this way."
        case .manner where teachesLength: "Counts towards how long replies are."
        case .manner: said.by == "rules" ? "Replies follow this from now on." : "Nothing for next time."
        case .correction, .wrong: "Nothing for next time, only that this was wrong."
        case .undone: "That this was undone."
        case .again: "That you had to ask twice."
        case .stopped: "That you stopped it."
        case .unclear: "Nothing, as it wasn't clear enough."
        }
    }
}
