import SwiftUI

/// Settings › My voice: whose requests count, reading sentences aloud so their voices are known, and trying it out.
struct VoiceCheckSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var check = VoiceCheck.shared
    @State private var listening: Task<Void, Never>?
    @State private var step: Step?   // nil: getting ready
    @State private var reading = ReadAlong([])
    @State private var part = (now: 1, of: 1)
    @State private var newName = ""
    @State private var result: (text: String, icon: String)?

    private enum Step { case reading, repeating, learning, testing, trying }
    private enum Who { case everyone, me, people }

    /// What was read aloud before. Tests still learn voices from them.
    static let sentences = ["The morning train was late again, so we walked along the river.", "Please bring three warm jackets and a bottle of water.",
                            "Could you tell me which bus goes to the museum?", "Fresh bread, green apples and a little cheese would be perfect."]

    var body: some View {
        Form {
            SettingsNote(.voice, "Choose whose requests to accept. To change the name you say to wake the assistant, go to Speech.")
            Section {
                Picker("Listen to", selection: who) {
                    Text("Everyone").tag(Who.everyone)
                    Text("Only me").tag(Who.me)
                    Text("People I add").tag(Who.people)
                }
                .pickerStyle(.segmented)
                if settings.onlyMyVoice { status }
            } footer: {
                switch who.wrappedValue {
                case .everyone: Hint("Anyone in the room can ask.")
                case .me: Hint("Ignores everyone else, except “stop”.", more: "What other people say is left out even while you talk.")
                case .people: Hint("Knows who says what. Ignores everyone else, except “stop”.")
                }
            }
            if settings.onlyMyVoice, check.state == .ready {
                Section {
                    if listening != nil { hearing } else { voices }
                    if let result { Label(Interface.text(result.text), systemImage: result.icon).fixedSize(horizontal: false, vertical: true) }
                } header: { Text("Voices") } footer: {
                    if listening == nil {
                        Hint("Read 12 short and long sentences aloud, about 2 minutes. Then do the same in the phone app.",
                             more: "Each round has other sentences and adds to what it knows. The voice stays on this Mac, with three seconds of its sound. A recording, an AI copy or a very similar voice can still get through.")
                    }
                }
            }
            if check.isOwnerKnown {
                Section {
                    Toggle("Learn from voice requests", isOn: $settings.learnFromRequests)
                        .disabled(!settings.onlyMyVoice)
                    LabeledContent("Requests learned across devices") {
                        Text(verbatim: String(check.adaptation.count))
                    }
                    if check.adaptation.count > 0 {
                        Button("Reset voice learning", role: .destructive) { check.forgetAdaptation() }
                    }
                    if check.adaptationError { Text("Couldn’t save voice learning changes.").foregroundStyle(.red) }
                } footer: {
                    Text("With voice checks on, clear requests help recognition after three matches per input. Only averages stay on this Mac. Reset keeps your recordings. Unlocking always uses your original training.")
                }
            }
            UnlockSettings()
        }
        .settingsPage("My voice")
        .onAppear { if settings.onlyMyVoice { Task { await check.load() } } }
        .onDisappear { listening?.cancel() }
    }

    private var who: Binding<Who> {
        Binding { !settings.onlyMyVoice ? .everyone : settings.alsoGuests ? .people : .me } set: { new in
            (settings.onlyMyVoice, settings.alsoGuests, result) = (new != .everyone, new == .people, nil)
            listening?.cancel()
            if new != .everyone { Task { await check.load() } }
        }
    }

    @ViewBuilder private var status: some View {
        switch check.state {
        case .ready: if !check.isOn { Hint("Record your voice first. Until then it listens to everyone.", icon: "exclamationmark.circle") }
        case .failed:
            HStack {
                Hint("Couldn't get ready, so it listens to everyone.", icon: "exclamationmark.circle")
                Button("Try again") { Task { await check.load() } }
            }
        case .idle, .loading:
            HStack { ProgressView().controlSize(.small); Hint("Getting ready…") }
        }
    }

    // MARK: Whose voices are known

    @ViewBuilder private var voices: some View {
        row(for: nil)
        if settings.alsoGuests {
            ForEach(check.guests, id: \.self) { row(for: $0) }
            HStack {
                TextField("Add a person", text: $newName, prompt: Text("Name")).onSubmit(addPerson)
                Button("Record", systemImage: "mic", action: addPerson).disabled(VoiceCheck.name(from: newName) == nil)
            }
        }
        Toggle("I also speak Mandarin", isOn: Binding { settings.readsMandarin } set: { settings.readsMandarin = $0 })
        if check.isOn { LabeledContent("Does it know you?") { Button("Try it") { listen(tryIt) } } }
    }

    private func row(for guest: String?) -> some View {
        let known = check.profiles.filter { $0.guest == guest }, name = guest ?? tr("You"), microphones = known.filter(\.isMicrophoneKnown).map(\.microphone)
        return LabeledContent {
            Button(known.isEmpty ? "Record" : "Train more", systemImage: "mic") { record(guest) }
            if !known.isEmpty {
                Button("Delete", systemImage: "trash", role: .destructive) { delete(guest) }
                    .labelStyle(.iconOnly).help("Delete this voice").accessibilityLabel("Delete the voice of \(name)")
            }
        } label: {
            Text(name)
            if !known.isEmpty {
                Text(microphones.isEmpty ? tr("Recorded") : microphones.joined(separator: ", "))
                if known.allSatisfy({ $0.sample == nil }) { Text("Record again for noisy rooms.").foregroundStyle(Brand.ember) }
            }
        }
    }

    private func addPerson() {
        guard let name = VoiceCheck.name(from: newName) else { return }
        newName = ""
        record(name)
    }

    @ViewBuilder private var hearing: some View {
        switch step {
        case .reading, .repeating, .testing, .learning:
            ProgressView(value: Double(reading.read), total: Double(max(1, reading.total))) {
                Group {
                    switch step {
                    case .learning: Text("Getting to know the voice…")
                    case .repeating: Text("These didn't come through well. Please read them once more.")
                    case .testing: Text("Now a test, with sentences it hasn't heard. Read aloud.")
                    default: Text("Part \(part.now) of \(part.of). Read aloud. Pause after each.")
                    }
                }.font(.caption)
            }
            .animation(.default, value: reading.read)
            ReadAlongView(reading: reading)
        case .trying: Text("Say anything, then pause.")
        case nil: Text("Getting ready…")
        }
        HStack {
            if step == nil || step == .learning { ProgressView().controlSize(.small) } else {
                Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(Brand.coral).accessibilityLabel("Listening")
            }
            Spacer()
            Button("Cancel") { listening?.cancel() }
        }
    }

    // MARK: Listening

    private func record(_ guest: String?) {
        listen {
            let training = VoiceTraining(check, guest: guest, microphone: check.microphone ?? "this microphone", withMandarin: settings.readsMandarin, used: &settings.readSentences)
            let lessons = Array(training.lessons.indices), parts = stride(from: 0, to: lessons.count, by: 4).map { Array(lessons[$0..<min(lessons.count, $0 + 4)]) }
            for (n, some) in parts.enumerated() {
                part = (n + 1, parts.count)
                try await read(some, of: training, .reading)
            }
            step = .learning
            learning: while true {
                switch try await training.learn() {
                case .again(let some):
                    // The Mac shows no more than fit.
                    for from in stride(from: 0, to: some.count, by: 4) { try await read(Array(some[from..<min(some.count, from + 4)]), of: training, .repeating) }
                    step = .learning
                case .learned, .different: break learning
                }
            }
            let tests = Array(training.lessons.count..<training.all.count)
            var known = 0
            try await read(tests, of: training, .testing)
            for n in tests where training.test(n).now { known += 1 }
            let score = tr("It recognized \(known) of \(tests.count) new sentences.")
            result = ((guest.map { tr("Done. \(AppName.current) now knows \($0)'s voice.") } ?? tr("Done. \(AppName.current) now knows your voice.")) + " " + score, known * 2 > tests.count ? "checkmark.circle" : "exclamationmark.triangle")
        }
    }

    /// Those that didn't come through are read again, twice at most: `learn` asks for what is still missing.
    private func read(_ some: [Int], of training: VoiceTraining, _ step: Step) async throws {
        var left = some
        for round in 0..<3 where !left.isEmpty {
            let heard = try await VoiceCheck.readAloud($reading, left.map { training.all[$0] }, to: Voice.shared.tap) { self.step = round == 0 ? step : .repeating }
            var missing: [Int] = []
            for (n, sound) in zip(left, heard) {
                if try await training.take(sound, for: n, heard: { await Dictation.shared.transcribe($0) }) != nil { missing.append(n) }
            }
            left = missing
        }
    }

    private func tryIt() async throws {
        step = .trying
        result = switch await OwnWords(check).listen(to: try await VoiceCheck.nextSentence(from: Voice.shared.tap)).who {
        case .owner: (tr("That's you."), "checkmark.circle")
        case .guest(let name): (tr("That's \(name)."), "checkmark.circle")
        case .several(let people): (tr("That's \(people.map { $0 ?? tr("you") }.formatted(.list(type: .and).locale(settings.ownLanguage.locale)))."), "checkmark.circle")
        case .unsure, .someoneElse: (settings.alsoGuests && !check.guests.isEmpty ? tr("That didn't sound like anyone I know. If it was, record again.") : tr("That didn't sound like you. If it was, record again."), "person.fill.xmark")
        case .off: (tr("Something went wrong. Please try again."), "exclamationmark.triangle")
        }
    }

    /// Borrows the microphone from requests and waking by name, and gives it back.
    private func listen(_ use: @escaping () async throws -> Void) {
        guard listening == nil else { return }
        (result, step) = (nil, nil)
        listening = Task {
            defer { listening = nil }
            guard await Voice.requestAuthorization() else {
                result = (tr("\(AppName.current) needs Microphone access in System Settings › Privacy & Security."), "mic.slash")
                return
            }
            Voice.shared.stop()
            defer { if !Session.shared.micOn { Voice.shared.stop() } }
            do {
                try Voice.shared.openMicrophone()
                Voice.shared.tap.onVoice = nil
                try await use()
            } catch is CancellationError {} catch {
                result = ((error as? ToolError)?.message ?? error.localizedDescription, "exclamationmark.triangle")
            }
        }
    }

    private func delete(_ guest: String?) {
        do { try check.save(check.profiles.filter { $0.guest != guest }); result = nil } catch { result = (tr("Couldn't delete it: \(error.localizedDescription)"), "exclamationmark.triangle") }
    }
}

extension VoiceCheck {
    /// It goes in front of what they say, so it has to be one short line that can't be taken for somebody else's.
    nonisolated static func name(from typed: String) -> String? {
        let name = String(typed.filter { $0.isLetter || $0.isNumber || " -'’.".contains($0) }.trimmingCharacters(in: .whitespaces).prefix(30))
        return name.isEmpty || ["me", "you"].contains(name.lowercased()) ? nil : name
    }

    /// The sound of each sentence. `reading` follows along, word by word.
    static func readAloud(_ reading: Binding<ReadAlong>, _ sentences: [VoiceSentence], to tap: AudioTap, whenReady: () -> Void = {}) async throws -> [[Float]] {
        let new = ReadAlong(sentences.map(\.text)), isEnglish = !sentences.contains(where: \.isMandarin)
        // shortcut: without Apple's speech models a sentence lights up after its pause, not word by word. Use `SFPartials` too if many Macs lack them.
        // It only follows English; Mandarin sentences light up after their pause.
        let live = !isEnglish ? nil : await AnalyzerPartials.make(wordByWord: true) { text in
            Task { @MainActor in if reading.wrappedValue.id == new.id { reading.wrappedValue = reading.wrappedValue.hearing(text) } }
        }
        defer { live?.cancel() }
        try Task.checkCancellation()
        if Session.shared.micOn { throw CancellationError() }
        tap.reset(sink: live)
        reading.wrappedValue = new
        whenReady()
        var heard: [[Float]] = []
        while heard.count < new.sentences.count {
            let said = try await nextSentence(from: tap, readingFor: 60, atLeast: VoiceTraining.shortest(sentences[heard.count].size)) {
                // Without live text the tap begins anew after 0.8 s of quiet, so a longer pause would never be seen.
                live == nil || reading.wrappedValue.endsWithPause(after: heard.count) ? 0.7 : 2.5
            }
            let read = max(1, min(sentences.count, reading.wrappedValue.finished) - heard.count)
            heard += parts(of: said, lengths: sentences[heard.count..<heard.count + read].map(\.text.count))
            reading.wrappedValue = reading.wrappedValue.finishing(heard.count)
        }
        return heard
    }

    /// Several sentences read without a pause, as if there had been one after each.
    /// `lengths`: how long each of them is, compared with the others.
    nonisolated static func parts(of said: [Float], lengths: [Int]) -> [[Float]] {
        let speech = stretches(in: said), total = max(1, lengths.reduce(0, +))
        guard lengths.count > 1, let start = speech.first?.lowerBound, let end = speech.last?.upperBound else { return [said] }
        var before = 0
        return lengths.map { length in
            defer { before += length }
            return Array(said[start + (end - start) * before / total..<start + (end - start) * (before + length) / total])
        }
    }

    /// The next thing said for `atLeast` this many seconds, once there is a `pause` of that many seconds. Gives way when the user starts a request instead.
    static func nextSentence(from tap: AudioTap, giveUpAfter limit: TimeInterval = 20, readingFor longest: TimeInterval = 20, atLeast: TimeInterval = 1.5, pause: () -> TimeInterval = { 0.7 }) async throws -> [Float] {
        _ = tap.takeSamples()
        let began = Date()
        while Date().timeIntervalSince(began) < (tap.lastLoud > began ? longest : limit) {
            try await Task.sleep(for: .milliseconds(100))
            if Session.shared.micOn { throw CancellationError() }
            guard tap.lastLoud > began else { continue }
            tap.keepEverything()
            guard tap.quietTime > pause() else { continue }
            let said = tap.samplesSoFar()
            if Double(stretches(in: said).reduce(0) { $0 + $1.count }) >= atLeast * Dictation.sampleRate { return said }
        }
        throw ToolError.failed("I couldn't hear a whole sentence. Check the microphone in System Settings › Sound, then try again.")
    }
}
