import SwiftUI

/// "Teach": pick what you would have wanted to hear in 30 short situations, and see what was learned from it.
struct TeachingSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var teaching = Teaching.shared
    @State private var isPractising = false
    @State private var isForgetting = false

    var body: some View {
        if isPractising, let situation = teaching.next {
            PracticeCard(situation: situation) { isPractising = false }.id(situation.id)
        } else {
            overview
        }
    }

    private var overview: some View {
        Form {
            Section("How it reports back") {
                Text("Show \(AppName.current) what you like to hear, and how briefly. You get \(Situation.all.count) short situations and pick the answer you'd want, or say it your way. It takes about five minutes, and you can stop after \(Teaching.enoughLessons).")
                    .foregroundStyle(.secondary)
                if !teaching.lessons.isEmpty {
                    ProgressView(value: Double(teaching.lessons.count), total: Double(Situation.all.count)) {
                        Text("\(teaching.lessons.count) of \(Situation.all.count) answered")
                    }
                    .tint(Brand.coral)
                }
                HStack {
                    if teaching.next != nil {
                        Button(teaching.lessons.isEmpty ? "Start" : "Go on") { isPractising = true }
                    }
                    Button(settings.reportGuide.isEmpty ? "Learn from my answers" : "Learn again") { Task { await teaching.learn() } }
                        .disabled(teaching.isLearning || teaching.lessons.count < Teaching.enoughLessons)
                    if teaching.isLearning { ProgressView().controlSize(.small); Text("Asking Claude…").foregroundStyle(.secondary) }
                }
                if let problem = teaching.problem { Text(problem).foregroundStyle(.red) }
            }
            if !settings.reportGuide.isEmpty {
                Section("What it learned") {
                    if let fit = teaching.fit {
                        Text("In \(fit.of) situations kept aside as a test, it now picks your answer \(fit.after) times. Before, it was \(fit.before).")
                    }
                    TextEditor(text: $settings.reportGuide).font(.system(size: 12)).frame(height: 110).accessibilityLabel("What it learned")
                    Text("You can change this text. It counts from the next request on.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !teaching.corrections.isEmpty {
                Section("What you said about real replies") {
                    ForEach(teaching.corrections.indices, id: \.self) { i in
                        VStack(alignment: .leading) {
                            Text("“\(teaching.corrections[i].comment)”")
                            Text("about: \(teaching.corrections[i].reply)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
            Section {
                Text("After any reply you can also say “too long” or “next time also tell me how long it took”. Claude itself isn't changed; your answers are added to its instructions, and sent to Claude with your requests.")
                    .font(.caption).foregroundStyle(.secondary)
                if !teaching.lessons.isEmpty || !teaching.corrections.isEmpty {
                    Button("Forget everything it learned", role: .destructive) { isForgetting = true }
                        .confirmationDialog("Forget your answers and what was learned from them?", isPresented: $isForgetting) {
                            Button("Forget", role: .destructive) { teaching.forgetAll() }
                        }
                }
            }
            ReactionSettings()
        }
        .formStyle(.grouped)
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
                Text("You: “\(situation.request)”").font(.title3.weight(.semibold))
                Text(situation.facts).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("What would you like to hear?").font(.headline)
            ForEach(situation.choices.indices, id: \.self) { i in
                Button { teaching.answer(situation, situation.choices[i]) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(i + 1)").font(.caption.weight(.bold)).foregroundStyle(Brand.coral)
                        Text(situation.choices[i].isEmpty ? "Nothing, I can see it" : situation.choices[i])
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
