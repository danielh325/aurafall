import AVFoundation
import CoreAudio

/// "Hi Jarvis" and "bye". The name is the user's own choice, so speech recognition may well spell it another way.
struct WakeName {
    static let standard = "Jarvis"
    private static let greetings: Set<String> = ["hi", "hey", "hello", "hiya", "high", "ok", "okay", "yo"]
    /// What "hi" and "hey" are misheard as. Ordinary words, so they only count at the very start: "A Jarvis, open Chrome".
    private static let misheardGreetings = ["hey", "hi", "he", "hay", "ha", "a", "i", "i'm", "k"]
    private let letters: String, wordCount: Int

    init(_ name: String) {
        let chosen = Self.words(name).isEmpty ? Self.standard : name
        letters = Self.words(chosen).map(\.text).joined()
        wordCount = Self.words(chosen).count
    }

    /// What was said after "Hi Jarvis", "" if that was all, or nil if it wasn't said.
    func rest(of text: String) -> String? {
        let words = Self.words(text)
        func after(_ word: Int) -> Substring { text[words[word].range.upperBound...] }
        func trimmed(_ rest: Substring) -> String { rest.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
        for (i, word) in words.enumerated().reversed() where Self.greetings.contains(word.text) {
            if let end = nameEnd(in: words, from: i + 1) { return trimmed(after(end)) }
        }
        guard let first = words.first?.text else { return nil }
        // Then a pause must follow the name, or "A Friday would work" would wake a Friday.
        let glued = letters.count >= 4 && Self.misheardGreetings.contains { first.hasPrefix($0) && matches(String(first.dropFirst($0.count))) }   // "Hijarvis"
        guard let end = glued ? 0 : Self.misheardGreetings.contains(first) ? nameEnd(in: words, from: 1) : nil else { return nil }
        let rest = after(end)
        return rest.first.map { ",.!?".contains($0) } ?? true ? trimmed(rest) : nil
    }

    /// The name may be heard as several words ("jar vis"); the closest match counts.
    private func nameEnd(in words: [(text: String, range: Range<String.Index>)], from start: Int) -> Int? {
        guard start < words.count else { return nil }
        return (start..<min(words.count, start + 2 + wordCount)).filter { matches(words[start...$0].map(\.text).joined()) }
            .min { distance(words[start...$0]) < distance(words[start...$1]) }
    }

    /// Only "bye" and what people say around it, so "say bye to Maya" is still a request.
    func isGoodbye(_ text: String) -> Bool {
        let said = Self.words(text).map(\.text).filter { !matches($0) }
        if said.contains(where: ["bye", "goodbye", "byebye"].contains) { return said.allSatisfy(Self.farewell.contains) }
        return said.contains { ["by", "buy"].contains($0) } && said.allSatisfy(["by", "buy", "good", "ok", "okay", "thanks", "thank", "you"].contains)   // "bye", misheard
    }
    private static let farewell: Set<String> = ["bye", "goodbye", "byebye", "good", "ok", "okay", "alright", "great", "perfect", "thanks", "thank", "you", "so", "much", "very", "for", "now", "then", "see",
                                                "later", "that's", "all", "well", "um", "uh", "and", "hey", "by", "buy", "everyone", "there", "have", "a", "nice", "day", "night"]

    private func distance(_ words: ArraySlice<(text: String, range: Range<String.Index>)>) -> Int { Self.edits(words.map(\.text).joined(), letters) }
    private func matches(_ heard: String) -> Bool {
        let slack = letters.count < 4 ? 0 : letters.count < 7 ? 1 : 2, sound = Self.consonants(letters)
        func accented(_ sound: String) -> String { sound.replacingOccurrences(of: "r", with: "").replacingOccurrences(of: "b", with: "v") }   // "Jivas", "Jabis"
        return Self.edits(heard, letters) <= slack || sound.count >= 3 && Self.consonants(heard) == sound
            || accented(sound).count >= 3 && heard.count >= letters.count - 1 && Self.edits(heard, letters) <= letters.count * 2 / 3 && accented(Self.consonants(heard)) == accented(sound)
    }

    private static func words(_ text: String) -> [(text: String, range: Range<String.Index>)] {
        text.ranges(of: #/[\p{L}\p{N}'’]+/#).map { (text[$0].lowercased().replacingOccurrences(of: "’", with: "'"), $0) }
    }

    /// How it sounds without its vowels, which are what gets misheard: "Jervis" and "Jarvus" are both "jrvs".
    private static func consonants(_ word: String) -> String {
        word.replacingOccurrences(of: "ph", with: "f").reduce(into: "") { out, letter in
            let sound: Character = ["c": "k", "q": "k", "z": "s"][letter] ?? letter
            if !"aeiouyhw'".contains(sound), out.last != sound { out.append(sound) }
        }
    }

    /// Letters to change, add or drop to get from one word to the other.
    private static func edits(_ a: String, _ b: String) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            for (j, y) in b.enumerated() { next.append(min(row[j] + (x == y ? 0 : 1), row[j + 1] + 1, next[j] + 1)) }
            row = next
        }
        return row[b.count]
    }
}

enum Microphone {
    /// The Mac's own microphone when the chosen one is Bluetooth: with AirPods' microphone on all day, music would sound like a phone call.
    static func builtInInsteadOfBluetooth() -> AudioDeviceID? {
        let bluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].map(Int32.init(bitPattern:))
        guard let chosen = AVCaptureDevice.default(for: .audio), bluetooth.contains(chosen.transportType) else { return nil }
        return builtIn()
    }

    static func builtIn() -> AudioDeviceID? {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        guard let own = all.first(where: { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) }) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = own.uniqueID as CFString, device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), &uid, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}
