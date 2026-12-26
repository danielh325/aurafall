import AVFoundation

/// Reads replies aloud with Kokoro, or one of the Mac's own voices. Nothing leaves the computer.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private static let echoTail: Duration = .milliseconds(250)   // the room keeps sounding briefly after speech ends
    nonisolated static let deviceSettles: Duration = .milliseconds(300)   // a new sound device isn't usable at once

    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var playback: Task<Void, Never>?
    var isSpeaking: Bool { current != nil || playback != nil }

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    /// `here` is for the Mac itself, even if a phone asked last.
    func say(_ text: String?, here: Bool = false) {
        if !here, PhoneLink.shared.origin != nil { return PhoneLink.shared.say(text) }
        guard AppSettings.shared.speakReplies, !Away.isUserGone(), let text = text?.plainText, !text.isEmpty else { return }
        if Session.shared.micOn, !Session.shared.input.isEmpty { return }   // never talk over the user
        stop()
        // shortcut: the mic is deaf while Aurafall talks, so "stop" can't be said over it. Listening anyway finds it at most 7 times in 12; that needs echo cancellation.
        Voice.shared.setMuted(true)
        guard Language.of(text) == .en, let voice = NaturalVoice.id(chosen: AppSettings.shared.voiceID), NaturalVoice.shared.state == .ready else { return speakWithMacVoice(text) }
        playback = Task {
            do {
                try await NaturalVoice.shared.play(text, voice: voice)
                try await Task.sleep(for: Self.echoTail)
            } catch {
                guard !Task.isCancelled else { return }
                NSLog("Aurafall voice: Kokoro failed, using the Mac's voice: \(error)")
                playback = nil
                return speakWithMacVoice(text)
            }
            guard !Task.isCancelled else { return }   // stopped, or a newer reply is playing
            playback = nil
            Voice.shared.setMuted(false)
        }
    }

    private func speakWithMacVoice(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = (Language.of(text) == .zh ? ChineseVoice.macVoice : nil) ?? Self.voice(chosen: AppSettings.shared.voiceID)   // an English voice can't read Chinese
        current = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
        guard isSpeaking else { return }
        playback?.cancel()
        playback = nil
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        Voice.shared.setMuted(false)
    }

    /// Gets the chosen voice ready; otherwise the first reply starts late.
    func warmUp() {
        guard AppSettings.shared.speakReplies else { return }
        if NaturalVoice.id(chosen: AppSettings.shared.voiceID) != nil { Task { await NaturalVoice.shared.load() } }
        let utterance = AVSpeechUtterance(string: "Ready")
        utterance.voice = Self.voice(chosen: AppSettings.shared.voiceID)
        synthesizer.write(utterance) { _ in }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in
            try? await Task.sleep(for: Self.echoTail)
            guard let now = self.current, ObjectIdentifier(now) == finished else { return }   // a newer reply is playing
            self.current = nil
            Voice.shared.setMuted(false)
        }
    }

    // MARK: Voices

    /// English voices apps may use, best first. macOS also lists Siri voices but won't load them, hence the check.
    static func voices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) && AVSpeechSynthesisVoice(identifier: $0.identifier) != nil }
            .sorted { rank($0.quality, $0.language, $0.name) > rank($1.quality, $1.language, $1.name) }
    }

    /// Quality first, then US English, then Samantha, the clearest of the basic voices.
    nonisolated static func rank(_ quality: AVSpeechSynthesisVoiceQuality, _ language: String, _ name: String) -> Int {
        quality.rawValue * 4 + (language == "en-US" ? 2 : 0) + (name == "Samantha" ? 1 : 0)
    }

    static func voice(chosen id: String) -> AVSpeechSynthesisVoice? {
        (id.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: id)) ?? voices().first
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality = switch voice.quality { case .premium: ", premium"; case .enhanced: ", enhanced"; default: "" }
        return "\(voice.name) (\(voice.language)\(quality))"
    }
}
