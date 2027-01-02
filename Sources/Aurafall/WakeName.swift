import AVFoundation
import CoreAudio

/// "Hi Jarvis" and "bye". The name is the user's own choice, so speech recognition may well spell it another way.
struct WakeName {
    static let standard = "Jarvis"
    private static let greetings: Set<String> = ["hi", "hey", "hello", "hiya", "high", "ok", "okay", "yo"]
    /// What "hi" and "hey" are misheard as. Ordinary words, so they only count at the very start: "A Jarvis, open Chrome".
    private static let misheardGreetings = ["hey", "hi", "he", "hay", "ha", "a", "i", "i'm", "k", "fay", "faye", "pei"]
    private let letters: String, wordCount: Int

    init(_ name: String) {
        let chosen = Self.words(name).isEmpty ? Self.standard : name
        letters = Self.words(chosen).map(\.text).joined()
        wordCount = Self.words(chosen).count
    }

    /// What was said after "Hi Jarvis", "" if that was all, or nil if it wasn't said.
    func rest(of text: String) -> String? {
        guard QuickRoute.dictation(text) == nil else { return nil }
        let words = Self.words(text)
        func after(_ word: Int) -> Substring { text[words[word].range.upperBound...] }
        func trimmed(_ rest: Substring) -> String {
            let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
            let command = String(rest.drop { $0.isWhitespace || $0.isPunctuation })
            if QuickRoute.dictation(command) != nil { return command }
            return rest.trimmingCharacters(in: trim)
        }
        if QuickRoute.isSpokenDictation(text), let first = words.first, Self.greetings.contains(first.text), let end = nameEnd(in: words, from: 1) {
            let command = trimmed(after(end))
            if QuickRoute.dictation(command) != nil { return command }
        }
        for (i, word) in words.enumerated().reversed() where Self.greetings.contains(word.text) {
            if let end = nameEnd(in: words, from: i + 1) { return trimmed(after(end)) }
        }
        guard let first = words.first?.text else { return nil }
        if letters == "jarvis", Self.greetings.contains(where: { first == $0 + letters }) { return trimmed(after(0)) }
        // Then a pause must follow the name, or "A Friday would work" would wake a Friday.
        let glued = letters.count >= 4 && Self.misheardGreetings.contains { first.hasPrefix($0) && matches(String(first.dropFirst($0.count))) }   // "Hijarvis"
        guard let end = glued ? 0 : Self.misheardGreetings.contains(first) ? nameEnd(in: words, from: 1) : nil else { return nil }
        let rest = after(end)
        return rest.first.map { ",.!?".contains($0) } ?? true ? trimmed(rest) : nil
    }

    /// In a Mandarin sentence, where no space follows the name: "Hey Javis帮我打开备忘录", "嘿贾维斯，打开备忘录". One short word may come before it, whatever "hey" was heard as.
    func rest(ofChinese text: String) -> String? {
        guard LanguageGuess.isChinese(text), let match = text.firstMatch(of: #/^\s*(?:[A-Za-z]{1,5}[\s,，.。!！]+|\p{Han}[\s,，.。!！]*)?([A-Za-z'’]{3,}|[贾加佳家嘉賈][维威維]斯)[\s,，.。!！?？]*/#) else { return nil }
        let name = match.1.lowercased()
        guard LanguageGuess.isChinese(name) ? letters == Self.standard.lowercased() : matches(name) else { return nil }
        return String(text[match.range.upperBound...])
    }

    /// The name may be heard as several words ("jar vis"); the closest match counts.
    private func nameEnd(in words: [(text: String, range: Range<String.Index>)], from start: Int) -> Int? {
        guard start < words.count else { return nil }
        return (start..<min(words.count, start + 2 + wordCount)).filter { matches(words[start...$0].map(\.text).joined()) }
            .min { distance(words[start...$0]) < distance(words[start...$1]) }
    }

    /// The name and nothing else, with or without a greeting: whoever says that wants to know if anybody is there.
    func isAlone(_ text: String) -> Bool {
        let words = Self.words(text).map(\.text)
        return rest(of: text) == "" || !words.isEmpty && (matches(words.joined()) || words.allSatisfy(matches))
    }

    /// Live text on its way to being only a greeting and the name: "Hey", "Hey, Jar". `isGreeted`: the greeting was left out already.
    func isBeginning(_ text: String) -> Bool {
        let words = Self.words(text).map(\.text)
        guard let first = words.first, Self.greetings.contains(first), words.count > 1 else { return words.count == 1 && words[0].count > 1 && letters.hasPrefix(words[0]) }
        return letters.hasPrefix(words.dropFirst().joined())
    }

    /// Said anywhere, whatever came before it: enough where something else has already heard a greeting, which is often taken for another word ("Say Jarvis").
    func isIn(_ text: String) -> Bool {
        rest(of: text) != nil || Self.words(text).contains { matches($0.text) }   // one word: "the jar is" isn't it
    }

    /// "Bye Jarvis", said to it: whether nothing but "okay, thanks" comes before it, and after it. Neither is so in "write bye Jarvis in the note".
    func bye(in text: String) -> (isFirst: Bool, isLast: Bool) {
        let words = Self.words(text)
        func isAside(_ part: ArraySlice<(text: String, range: Range<String.Index>)>) -> Bool { part.allSatisfy { Self.farewell.contains($0.text) || matches($0.text) } }
        if letters.count >= 4, let first = words.first?.text,
           Self.byes.contains(where: { first == $0 + letters }), isAside(words.dropFirst()) { return (true, true) }
        for i in words.indices where Self.byes.contains(words[i].text) || Self.misheardByes.contains(words[i].text) {
            guard let end = nameEnd(in: words, from: i + 1) else { continue }
            let isFirst = isAside(words[..<i]), isLast = isAside(words[(end + 1)...])
            return Self.byes.contains(words[i].text) ? (isFirst, isLast) : (isFirst && isLast, isFirst && isLast)   // "buy Jarvis a coffee"
        }
        return (false, false)
    }

    /// Stronger than a standalone "bye" for retries and talking over a reply.
    func isNamedGoodbye(_ text: String) -> Bool {
        let match = bye(in: text)
        return match.isFirst && match.isLast
    }

    /// The final transcription can lose the name. Keep earlier readings
    /// from this same pause, but require agreement with the amplified clip.
    func confirmsQuietGoodbye(_ readings: [String?], retry: String) -> Bool {
        readings.compactMap { $0 }.contains { confirmsFusedGoodbye($0, retry: retry) }
    }

    /// A joined farewell is only a reason to check the last word separately.
    /// Never take the last word alone as a dismissal or accept a longer request.
    func needsNameCheck(_ readings: [String?]) -> Bool {
        guard letters == "jarvis" else { return false }
        return readings.compactMap { $0 }.contains {
            let words = Self.words($0)
            guard words.count == 1, let word = words.first?.text, (7...9).contains(word.count),
                  ["baj", "bij", "byj"].contains(String(word.prefix(3))), word.hasSuffix("s") else { return false }
            return Self.edits(String(word.dropFirst(2)), "javas") <= 2
        }
    }

    func isNameAlone(_ text: String) -> Bool {
        let words = Self.words(text)
        guard words.count == 1, let word = words.first?.text, word.first == letters.first else { return false }
        return matches(word)
    }

    /// A quiet "Bye Jarvis" can be joined into one word ("Bijarvis",
    /// "Bajavas"). Require two short readings with similar onsets and at least
    /// one phonetic name match. Never use this for wake-up or ordinary text.
    func confirmsFusedGoodbye(_ text: String, retry: String) -> Bool {
        guard letters == "jarvis" else { return false }
        func suffix(_ text: String) -> String? {
            let words = Self.words(text)
            guard words.count == 1, let word = words.first?.text, (7...9).contains(word.count),
                  ["baj", "bij", "byj", "vaj", "vij"].contains(String(word.prefix(3))), word.hasSuffix("s") else { return nil }
            return String(word.dropFirst(2))
        }
        guard let first = suffix(text), let second = suffix(retry),
              [text, retry].contains(where: { Self.words($0).first?.text.first == "b" }) else { return false }
        let a = first.replacingOccurrences(of: "b", with: "v")
        let b = second.replacingOccurrences(of: "b", with: "v")
        return Self.edits(a, b) <= 1 && (matches(first) || matches(second))
    }

    /// "Bye Jarvis", or "bye" with only what people say around it, so "say bye to Maya" is still a request.
    func isGoodbye(_ text: String) -> Bool {
        if Chinese.isGoodbye(text, to: letters) || bye(in: text).isFirst { return true }
        func said(_ text: some StringProtocol) -> [String] { Self.words(String(text)).map(\.text).filter { !matches($0) } }
        let words = said(text), first = said(text.prefix { !".!?".contains($0) })
        // "Bye, Jeremy" is what a noisy "bye Jarvis" comes out as, and nothing to do in any case.
        for part in [words, words.last.map(Self.farewell.contains) == false ? words.dropLast() : [], first] where part.contains(where: Self.byes.contains) && part.allSatisfy(Self.farewell.contains) { return true }   // `first`: "Bye. Okay. Holy"
        return words.contains(where: Self.misheardByes.contains) && words.allSatisfy(["by", "buy", "good", "ok", "okay", "thanks", "thank", "you"].contains)
    }
    private static let byes: Set<String> = ["bye", "goodbye", "byebye"], misheardByes: Set<String> = ["by", "buy"]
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
    /// Not with the lid closed, which disconnects it.
    static func builtInInsteadOfBluetooth() -> AudioDeviceID? {
        guard !AwayCalls.lidClosed() else { return nil }
        let bluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].map(Int32.init(bitPattern:))
        guard let chosen = AVCaptureDevice.default(for: .audio), bluetooth.contains(chosen.transportType) else { return nil }
        return builtIn()
    }

    /// What the user knows the microphone in use as. `chosen`: by Aurafall; nil is the Mac's standard one. For that the engine has a device of its own,
    /// called "CADefaultDeviceAggregate-24691-0" and something else after every launch. AVCaptureDevice would take half a second when first asked.
    static func name(of chosen: AudioDeviceID?) -> String? {
        var address = global(kAudioObjectPropertyName), name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(chosen ?? standard(), &address, 0, nil, &size, &name) == noErr ? name?.takeRetainedValue() as String? : nil
    }

    private static func global(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func standard() -> AudioDeviceID {
        var address = global(kAudioHardwarePropertyDefaultInputDevice), device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    /// A closed lid disconnects the Mac's own microphone, so waiting for its name there would only cost power.
    static func isShutIn() -> Bool {
        guard AwayCalls.lidClosed() else { return false }
        var address = global(kAudioDevicePropertyTransportType), kind: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(builtInInsteadOfBluetooth() ?? standard(), &address, 0, nil, &size, &kind) == noErr && kind == kAudioDeviceTransportTypeBuiltIn
    }

    /// An open microphone keeps the whole Mac awake, which costs far more than listening does. Can be changed while it is open.
    @discardableResult
    static func letMacSleep(_ allowed: Bool) -> Bool { set(kAudioHardwarePropertySleepingIsAllowed, allowed ? 1 : 0) }

    /// Sound may come a little later. Counts for microphones opened from then on.
    @discardableResult
    static func savePower(_ on: Bool) -> Bool { set(kAudioHardwarePropertyPowerHint, on ? AudioHardwarePowerHint.favorSavingPower.rawValue : 0) }

    private static func set(_ selector: AudioObjectPropertySelector, _ value: UInt32) -> Bool {
        var address = global(selector), value = value
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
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
