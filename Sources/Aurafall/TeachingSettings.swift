import SwiftUI

/// "Teach": rules of your own, and what you would have wanted to hear in 30 short situations, with what was learned from it.
struct TeachingSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var teaching = Teaching.shared
    @State private var isPractising = false
    @State private var isForgetting = false
    @ObservedObject private var rules = TeachRules.shared
    @State private var section = TeachRule.Section.say
    @State private var shown = Self.firstRules
    @State private var draft: RuleDraft?
    @State private var isTrying = false
    @ObservedObject private var merge = TeachMerge.shared
    /// How many are listed at first. All of them count.
    static let firstRules = 10

    var body: some View {
        if isPractising, let situation = teaching.next {
            PracticeCard(situation: situation) { isPractising = false }.id(situation.id).settingsPage("Teach")
        } else {
            overview
        }
    }

    private var overview: some View {
        Form {
            SettingsNote(.teach, "Practice with sample questions or add a rule for how to answer and act.")
            conflictSection
            mergeSection
            ruleSection
            Section {
                if !teaching.lessons.isEmpty {
                    ProgressView(value: Double(teaching.lessons.count), total: Double(Situation.all.count)) {
                        Text("\(teaching.lessons.count) of \(Situation.all.count) answered")
                    }
                    .tint(Brand.coral)
                }
                HStack {
                    if teaching.next != nil {
                        Button(teaching.lessons.isEmpty ? "Start" : "Go on") { isPractising = true }.buttonStyle(.glassProminent)
                    }
                    Button(settings.reportGuide.isEmpty ? "Learn from my answers" : "Learn again") { Task { await teaching.learn() } }
                        .disabled(teaching.isLearning || teaching.lessons.count < Teaching.enoughLessons)
                    if teaching.isLearning { ProgressView().controlSize(.small); Text("Asking Claude…").foregroundStyle(.secondary) }
                }
                if let problem = teaching.problem { Text(Interface.text(problem)).foregroundStyle(.red) }
            } header: { Text("How it reports back") } footer: {
                Hint("Pick the answers you'd like to hear, about five minutes.", more: "You get \(Situation.all.count) short situations and can also answer in your own words. \(Teaching.enoughLessons) are enough to learn from. After any reply you can also say “too long” or “next time also tell me how long it took”. Claude itself isn't changed: your answers are added to its instructions and sent to Claude with your requests.")
            }
            if !settings.reportGuide.isEmpty {
                Section {
                    if let fit = teaching.fit { LabeledContent("Picks your answer", value: tr("\(fit.after) of \(fit.of) times, before \(fit.before)")) }
                    TextEditor(text: $settings.reportGuide).font(.system(size: 12)).scrollContentBackground(.hidden).frame(height: 110).accessibilityLabel("What it learned")
                } header: { Text("What it learned") } footer: { Hint("You can edit this. Counts from the next request on.") }
            }
            if !teaching.corrections.isEmpty {
                Section("What you said") {
                    ForEach(teaching.corrections.indices, id: \.self) { i in
                        VStack(alignment: .leading) {
                            Text("“\(teaching.corrections[i].comment)”")
                            Text("about: \(teaching.corrections[i].reply)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Button("Make it a rule…") { draft = RuleDraft(rule: TeachMove.rule(for: .correction(teaching.corrections[i])), source: .correction(teaching.corrections[i])) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            if !teaching.lessons.isEmpty || !teaching.corrections.isEmpty {
                Section {
                    Button("Forget everything it learned", role: .destructive) { isForgetting = true }
                        .confirmationDialog("Forget your answers and what was learned from them?", isPresented: $isForgetting) {
                            Button("Forget", role: .destructive) { teaching.forgetAll() }
                        }
                }
            }
            ReactionSettings()
        }
        .settingsPage("Teach")
        .sheet(item: $draft) { RuleForm(draft: $0) }
        .sheet(isPresented: $isTrying) { if section == .say { TryReplies() } else { TryActions() } }
        .onDisappear { Agent.shared.restartWhenIdle() }   // the text may have been edited
    }

    // MARK: Rules that say the same or disagree

    @ViewBuilder private var mergeSection: some View {
        let done = merge.done.filter { $0.kept.section == section }
        if !done.isEmpty {
            Section {
                ForEach(done.reversed()) { one in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Interface.rule(one.kept))
                            Text("Now also stands for: \(Interface.rule(one.gone))").font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Undo") { merge.undo(one) }.accessibilityLabel("Undo: \(one.gone.text)")
                    }
                }
                Button("OK") { merge.seen() }
            } header: { Text("Merged, as they said the same") }
        }
    }

    @ViewBuilder private var conflictSection: some View {
        let conflicts = merge.conflicts(section)
        if !conflicts.isEmpty {
            Section {
                ForEach(conflicts) { one in
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach([one.first, one.second]) { rule in
                            HStack(alignment: .firstTextBaseline) {
                                Text(Interface.rule(rule)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("Keep this") { rules.delete(rule.id == one.first.id ? one.second.id : one.first.id) }.accessibilityLabel("Keep only: \(rule.text)")
                            }
                        }
                        Button("Keep both") { merge.keepBoth(one) }
                    }
                }
            } header: { Text("These contradict each other") } footer: { Hint("Which one should count?") }
        }
    }

    // MARK: Rules

    private var ruleSection: some View {
        let all = rules.rules(section)
        return Section {
            Picker("Section", selection: $section) { ForEach(TeachRule.Section.allCases) { Text(Interface.text($0.title)).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            if all.isEmpty { Text("No rules yet").foregroundStyle(.secondary) }
            ForEach(all.prefix(shown)) { row($0) }
            if all.count > shown { Button("Show more (\(all.count - shown))") { shown += 20 } }
            HStack {
                Button("Add rule…") { draft = RuleDraft(rule: TeachRule(section: section, when: "", wish: ""), isNew: true) }.buttonStyle(.glassProminent)
                Button("Try it…") { isTrying = true }
            }
            let lines = section == .act ? TeachMove.lines : []
            if !lines.isEmpty {
                DisclosureGroup("From your custom instructions") {
                    ForEach(lines, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline) {
                            Text(line).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Make it a rule…") { draft = RuleDraft(rule: TeachMove.rule(for: .line(line)), source: .line(line)) }.buttonStyle(.borderless).accessibilityLabel("Make it a rule: \(line)")
                        }
                    }
                }
            }
        } header: { Text("Rules") } footer: {
            Hint("Or just say it: \(section == .say ? tr("“When a task fails, tell me why in one sentence.”") : tr("“When I ask for my Instagram DMs, use the tab that’s open.”"))",
                 more: "\(AppName.current) reads the rule back and saves it after your yes. What you say in a request always comes before a rule, and a rule for something specific before a general one. Rules go to your AI along with the requests they may matter for. They never change what \(AppName.current) asks you first.")
        }
    }

    private func row(_ rule: TeachRule) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                pair("When", rule.isAlways ? tr("Always") : rule.when)
                pair("Do", rule.wish)
                if rule.isPaused { Label("Paused", systemImage: "pause.circle").font(.caption).foregroundStyle(Brand.ember) }
            }
            .opacity(rule.isPaused ? 0.6 : 1)
            Spacer(minLength: 0)
            Menu {
                Button("Edit…") { draft = RuleDraft(rule: rule) }
                Button(rule.isPaused ? "Resume" : "Pause") { rules.pause(rule.id, !rule.isPaused) }
                Button("Delete", role: .destructive) { rules.delete(rule.id) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Change this rule: \(rule.text)")
        }
    }
    private func pair(_ title: LocalizedStringKey, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A rule being written, new or not.
struct RuleDraft: Identifiable {
    let id = UUID()
    var rule: TeachRule
    /// What was taught before, and becomes this rule.
    var source: TeachMove.Source? = nil
    var isNew = false
}

/// "When", "Do" and "Save".
struct RuleForm: View {
    let draft: RuleDraft
    @Environment(\.dismiss) private var dismiss
    @State private var isAlways: Bool
    @State private var when: String
    @State private var wish: String
    @State private var section: TeachRule.Section

    init(draft: RuleDraft) {
        self.draft = draft
        _isAlways = State(initialValue: draft.rule.isAlways && !draft.isNew)
        _when = State(initialValue: draft.rule.when)
        _wish = State(initialValue: draft.rule.wish)
        _section = State(initialValue: draft.rule.section)
    }

    private var rule: TeachRule {
        var rule = draft.rule
        (rule.section, rule.when, rule.wish) = (section, isAlways ? "" : when, wish)
        return rule
    }
    /// What is missing, or can't be.
    static func problem(_ rule: TeachRule, isAlways: Bool) -> String? {
        if !isAlways, rule.when.trimmingCharacters(in: .whitespaces).isEmpty { return "Say when it counts, or choose Always." }
        return rule.problem
    }

    var body: some View {
        let problem = Self.problem(rule, isAlways: isAlways), others = problem == nil ? Array(TeachRules.shared.overlaps(rule).prefix(3)) : []
        Form {
            Section {
                if draft.source != nil { Picker("Kind", selection: $section) { ForEach(TeachRule.Section.allCases) { Text(Interface.text($0.title)).tag($0) } } }
                Toggle("Always", isOn: $isAlways)
                if !isAlways { TextField("When", text: $when, prompt: Text(section == .say ? "a task fails" : "I ask for my Instagram DMs"), axis: .vertical).lineLimit(1...3) }
                TextField("Do", text: $wish, prompt: Text(section == .say ? "Say why in one sentence" : "Use the Instagram tab that’s already open"), axis: .vertical).lineLimit(1...4)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem { Text(Interface.text(problem)).foregroundStyle(.red) } else { Text(Interface.rule(rule.tidied)).foregroundStyle(.secondary) }
                    if !others.isEmpty {
                        Label("You have rules about the same thing. If they disagree on what to do, it asks you:", systemImage: "arrow.triangle.branch").foregroundStyle(Brand.ember)
                        ForEach(others) { Text(verbatim: "• \(Interface.rule($0))\($0.isPaused ? tr(" (paused)") : "")").foregroundStyle(.secondary) }
                    }
                }
                .font(.caption).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let source = draft.source { TeachMove.accept(source, as: rule) } else { TeachRules.shared.save(rule) }
                    dismiss()
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).buttonStyle(.glass).frame(width: 460).frame(minHeight: 260, idealHeight: 320)
    }
}

/// One situation. Keys 1 to 3 pick an answer, so 30 of them go quickly.
private struct PracticeCard: View {
    let situation: Situation
    let onClose: () -> Void
    @ObservedObject private var teaching = Teaching.shared
    @State private var own = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProgressView(value: Double(teaching.lessons.count), total: Double(Situation.all.count)).tint(Brand.coral)
                Text("\(teaching.lessons.count + 1) of \(Situation.all.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("You: “\(Interface.text(situation.request))”").font(.title3.weight(.semibold))
                Text(Interface.text(situation.facts)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("What would you like to hear?").font(.headline)
            ForEach(situation.choices.indices, id: \.self) { i in
                Button { teaching.answer(situation, situation.choices[i]) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(i + 1)").font(.caption.weight(.bold)).foregroundStyle(Brand.coral)
                        Text(situation.choices[i].isEmpty ? tr("Nothing, I can see it") : Interface.text(situation.choices[i]))
                            .italic(situation.choices[i].isEmpty)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            TextField("Or in your own words, then Return", text: $own)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !own.trimmingCharacters(in: .whitespaces).isEmpty { teaching.answer(situation, own) } }
            Spacer(minLength: 0)
            HStack {
                Button("Back") { teaching.undo() }.disabled(teaching.lessons.isEmpty)
                Spacer()
                Button("Stop for now", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }
}
