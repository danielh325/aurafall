import AVFoundation
import SwiftUI

/// Settings › My voice: turning "Only my voice" on, reading a few sentences aloud, and trying it out.
struct VoiceCheckSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var check = VoiceCheck.shared
    @State private var listening: Task<Void, Never>?
    @State private var sentence: Int?   // which one is being read; nil while testing
    @State private var result: (text: String, icon: String)?

    private static let sentences = ["The morning train was late again, so we walked along the river.", "Please bring three warm jackets and a bottle of water.",
                                    "My neighbor's dog always barks when the mail arrives.", "She found an old photo of the harbor in a blue box.",
                                    "Could you tell me which bus goes to the museum?", "Fresh bread, green apples and a little cheese would be perfect."]

    var body: some View {
        Form {
            Section {
                Toggle("Only my voice", isOn: $settings.onlyMyVoice)
                    .onChange(of: settings.onlyMyVoice) { if settings.onlyMyVoice { Task { await check.load() } } else { listening?.cancel() } }
                note("\(AppName.current) ignores requests from other people in the room. “Stop” still works for everyone.")
                note("This isn't a lock. It keeps others from using \(AppName.current) by accident, but someone who sounds like you, a recording or an AI copy of your voice can get through.")
                if settings.onlyMyVoice { status }
            }
            if settings.onlyMyVoice, check.state == .ready {
                Section("Your voice") {
                    if listening != nil { reading } else { recorded }
                    if let result { Label(result.text, systemImage: result.icon).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if settings.onlyMyVoice { Task { await check.load() } } }
        .onDisappear { listening?.cancel() }
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var status: some View {
        switch check.state {
        case .ready: if check.profiles.isEmpty { note("Record your voice to start. Until then \(AppName.current) listens to everyone.") }
        case .failed:
            HStack {
                note("Couldn't get ready, so \(AppName.current) listens to everyone. Check your internet connection.")
                Spacer()
                Button("Try again") { Task { await check.load() } }
            }
        case .idle, .loading:
            HStack { ProgressView().controlSize(.small); note("Getting ready. The first time downloads about 29 MB.") }
        }
    }

    @ViewBuilder private var recorded: some View {
        ForEach(check.profiles, id: \.microphone) { profile in
            LabeledContent("Recorded with \(profile.microphone)") {
                Button("Delete", systemImage: "trash", role: .destructive) { delete(profile) }
                    .labelStyle(.iconOnly).help("Delete this recording of your voice").accessibilityLabel("Delete your voice recorded with \(profile.microphone)")
            }
        }
        HStack {
            Button(check.profiles.isEmpty ? "Record my voice" : "Record again") { listen(record) }
            Button("Test my voice") { listen(test) }.disabled(check.profiles.isEmpty)
        }
        note(check.profiles.isEmpty ? "You read \(Self.sentences.count) short sentences aloud, which takes about half a minute. Start with the microphone you use most. Only numbers that describe your voice are saved on this Mac, never a recording."
            : "You sound different through other headphones. If \(AppName.current) doesn't recognize you with them, connect them and choose Record again; it remembers your voice for each microphone.")
    }

    @ViewBuilder private var reading: some View {
        if let sentence {
            ProgressView(value: Double(sentence), total: Double(Self.sentences.count)) { Text("Read this aloud, then pause (\(sentence + 1) of \(Self.sentences.count))").font(.caption) }
            Text(Self.sentences[sentence]).font(.title3).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Say anything for a few seconds, then pause.")
        }
        HStack {
            Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(Brand.coral).accessibilityLabel("Listening")
            Spacer()
            Button("Cancel") { listening?.cancel() }
        }
    }

    // MARK: Listening

    private func record() async throws {
        let microphone = AVCaptureDevice.default(for: .audio)?.localizedName ?? "this microphone"
        var heard: [[Float]] = []
        for i in Self.sentences.indices {
            sentence = i
            heard.append(try await VoiceCheck.nextSentence(from: Voice.shared.tap))
        }
        try await check.learn(heard, microphone: microphone)
        result = ("Done. \(AppName.current) now knows your voice.", "checkmark.circle")
    }

    private func test() async throws {
        result = switch await check.judge(try await VoiceCheck.nextSentence(from: Voice.shared.tap)) {
        case .owner: ("That's you.", "checkmark.circle")
        case .someoneElse: ("That didn't sound like you. If it was, record your voice again with this microphone.", "person.fill.xmark")
        case .tooShort: ("I couldn't tell. Say a little more.", "questionmark.circle")
        case .off: ("Something went wrong. Please try again.", "exclamationmark.triangle")
        }
    }

    /// Borrows the microphone from requests and waking by name, and gives it back.
    private func listen(_ use: @escaping () async throws -> Void) {
        (result, sentence) = (nil, nil)
        listening = Task {
            defer { listening = nil }
            guard await Voice.requestAuthorization() else {
                result = ("\(AppName.current) needs Microphone access in System Settings › Privacy & Security.", "mic.slash")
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

    private func delete(_ profile: VoiceCheck.Profile) {
        do { try check.forget(profile); result = nil } catch { result = ("Couldn't delete it: \(error.localizedDescription)", "exclamationmark.triangle") }
    }
}

extension VoiceCheck {
    /// The next thing said for a second and a half or more, once there is a pause. Gives way when the user starts a request instead.
    static func nextSentence(from tap: AudioTap, giveUpAfter limit: TimeInterval = 20) async throws -> [Float] {
        _ = tap.takeSamples()
        let began = Date()
        while Date().timeIntervalSince(began) < limit {
            try await Task.sleep(for: .milliseconds(100))
            if Session.shared.micOn { throw CancellationError() }
            guard tap.lastLoud > began, tap.quietTime > 0.7 else { continue }
            let said = tap.samplesSoFar()
            if Double(await speech(in: said).count) >= 1.5 * Parakeet.sampleRate { return said }
        }
        throw ToolError.failed("I couldn't hear a whole sentence. Check the microphone in System Settings › Sound, then try again.")
    }
}
