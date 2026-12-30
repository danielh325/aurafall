import SwiftUI

/// "Teach": pick what you would have wanted to hear in 30 short situations, and see what was learned from it.
struct TeachingSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var teaching = Teaching.shared
    @State private var isPractising = false
    @State private var isForgetting = false

    var body: some View {
        if isPractising, let situation = teaching.next {
            PracticeCard(situation: situation) { isPractising = false }.id(situation.id).settingsPage("Teach")
        } else {
            overview
        }
    }

    private var overview: some View {
        Form {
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
        .onDisappear { Agent.shared.restartWhenIdle() }   // the text may have been edited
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
