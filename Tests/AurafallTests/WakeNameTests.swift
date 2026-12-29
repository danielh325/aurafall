import AVFoundation
import Foundation
import Testing
@testable import Aurafall

@Test func hearsItsName() {
    #expect(WakeName("Story").rest(of: "History repeats itself") == nil)
    let jarvis = WakeName("Jarvis")
    for (heard, rest) in [("Hi Jarvis.", ""), ("Hey, Jarvis, open Chrome.", "open Chrome"), ("High Jervis", ""), ("Hello Jarvus scroll down", "scroll down"), ("Hi Jar vis, what's on my screen?", "what's on my screen"),
                          ("So I told them. Okay Jarvis open Notes", "open Notes"), ("Hi Jarvis. Hi Jarvis, undo that", "undo that")] {
        #expect(jarvis.rest(of: heard) == rest, "\(heard)")
    }
    for text in ["Jarvis is a film character", "Hi Travis", "Hey Marvin, lunch?", "Okay, jobs are done", "Hey drivers", "Hi James", "Okay, the service is down", "Hi there", "", "I said hi"] { #expect(jarvis.rest(of: text) == nil, "\(text)") }
    for (heard, rest) in [("Hijaravis.", ""), ("A Jarvis, open Cursor", "open Cursor"), ("I Jarvis.", ""), ("Ha Javis", ""), ("K. Jarvis", ""), ("I'm Jarvis", ""), ("Hey Jivas, open cursor.", "open cursor"), ("Hey Jivers.", ""), ("Hi Jabis", ""), ("Hajabis.", ""), ("Faye Jarvis.", "")] { #expect(jarvis.rest(of: heard) == rest, "\(heard)") }   // what some voices come out as
    #expect(WakeName("Nova").rest(of: "ANOVA, open cursor") == "open cursor" && WakeName("Friday").rest(of: "A Friday, open Cursor") == "open Cursor")
    for (name, text) in [("Friday", "A Friday would work"), ("Friday", "It was a Friday, I think"), ("Computer", "A computer is on the desk"), ("Max", "IMAX."), ("Jarvis", "A service, please"), ("Jarvis", "He drives.")] {
        #expect(WakeName(name).rest(of: text) == nil, "\(text)")
    }
    #expect(WakeName("Iron Man").rest(of: "hey iron man, open Slack") == "open Slack" && WakeName("Max").rest(of: "hi Mac") == nil && WakeName("Max").rest(of: "hi Max") == "")
    #expect(WakeName("  ").rest(of: "hi jarvis") == "" && WakeName("민지").rest(of: "hi 민지") == "")
}

@Test func byeIsOnlyGoodbye() {
    let jarvis = WakeName("Jarvis")
    for text in ["Bye.", "bye bye", "Goodbye, Jarvis!", "Okay, thanks, bye", "Bye Jervis", "Thank you so much, bye for now", "By.", "Buy Jarvis"] { #expect(jarvis.isGoodbye(text), "\(text)") }
    for text in ["Say bye to Maya", "Buy now", "Write goodbye in the note", "By the way", "Buy milk", "Jarvis", "Okay", "Thank you", "Buy that one", ""] { #expect(!jarvis.isGoodbye(text), "\(text)") }
    // Its name makes it clear, whatever else is said around it.
    for text in ["Bye Jarvis. So what were you saying?", "Okay thanks, bye Jarvis, I need to go", "Bye. Okay. Holy", "Goodbye Jervis", "Bye, Jeremy.", "Okay, bye Javit"] { #expect(jarvis.isGoodbye(text), "\(text)") }
    for text in ["Open Notes, bye Jarvis", "I think that was everything, goodbye Jarvis."] { #expect(!jarvis.isGoodbye(text) && jarvis.bye(in: text).isLast, "\(text)") }   // done first
    for text in ["Say bye to Jarvis", "Write bye Jarvis in the note", "Buy Jarvis a coffee", "It was made by Jarvis", "Bye Maya. Open Notes", "Say goodbye", "Hi Jarvis"] {
        #expect(!jarvis.isGoodbye(text) && !jarvis.bye(in: text).isLast, "\(text)")
    }
}

@Test func theNearestVoiceIsFoundAmongOthers() {
    func tone(_ seconds: Double, _ level: Float) -> [Float] { (0..<Int(seconds * Dictation.sampleRate)).map { level * sin(Float($0) * 0.3) } }
    let far = tone(2, 0.01), near = AudioTap.nearVoice(in: far + tone(0.5, 0.2) + tone(0.3, 0.01), latest: true)
    #expect(abs(Double(near.start) / Dictation.sampleRate - 1.9) < 0.05)   // a tenth of a second before it
    #expect(near.samples.first == 0 && near.samples.suffix(4000).allSatisfy { $0 == 0 })
    let twoParts = tone(0.5, 0.2) + tone(0.6, 0) + tone(0.4, 0.2)
    #expect(AudioTap.nearVoice(in: twoParts).start == 0 && AudioTap.nearVoice(in: twoParts, latest: true).start > 15_000)
    #expect(AudioTap.nearVoice(in: []).samples.isEmpty)
}

@Test func theMacsOwnMicrophoneCanBeChosen() throws {
    guard let own = Microphone.builtIn() else { return }   // a Mac mini has none
    let engine = AVAudioEngine()
    try engine.inputNode.auAudioUnit.setDeviceID(own)
    #expect(engine.inputNode.auAudioUnit.deviceID == own)
    #expect(Microphone.name(of: own)?.isEmpty == false && Microphone.name(of: nil) == AVCaptureDevice.default(for: .audio)?.localizedName)
}

@Test func waitingForItsNameLetsTheMacSleep() {
    defer { Microphone.letMacSleep(false); Microphone.savePower(false) }
    #expect(Microphone.letMacSleep(true) && Microphone.savePower(true))
    #expect(AwayCalls.lidClosed() || !Microphone.isShutIn())
}

@MainActor @Test func theMacStaysAwakeWhileTheyTalkToIt() {
    let session = Session.shared, before = session.micOn
    defer { session.micOn = before }
    session.micOn = true
    let low = AppSettings.shared.awayBattery
    #expect(!Voice.mayMacSleep((low, false)))
    session.micOn = false
    #expect(Voice.mayMacSleep((low, false)) == !session.isBusy && Voice.mayMacSleep((nil, false)) == !session.isBusy)
    #expect(!Voice.mayMacSleep((low + 1, false)) && !Voice.mayMacSleep((low, true)), "asleep it couldn't hear its name")
}

@MainActor @Test func itSleepsUntilThereCanBeSomethingToHear() {
    let pause = Voice.looks[1]
    func sleeps(_ quiet: Double, seen: Bool = false, next: Double = 1.5) -> Double { Voice.untilNextLook(quiet: quiet, seen: seen, givenUp: 0.8, next: next) }
    #expect(sleeps(0) == pause)                        // still talking: a pause can't come sooner
    #expect(abs(sleeps(0.1) - (pause - 0.1)) < 0.001)  // quiet already, so it is ready the moment the pause is long enough
    #expect(sleeps(0, next: 0.1) == 0.1)
    #expect(sleeps(0.3, seen: true) == pause)          // whoever goes on must first pause again
    #expect(abs(sleeps(0.7, seen: true) - 0.1) < 0.001)
    #expect(sleeps(5) == 0.03 && sleeps(5, seen: true) == 0.03)
}

@Test func noiseIsNoReasonToLookForItsName() async throws {
    await record([("Samantha", 175, "Hi Jarvis")])
    let format = AVAudioFormat(standardFormatWithSampleRate: Dictation.sampleRate, channels: 1)!
    func hears(_ sound: [Float]) throws -> Bool {
        let tap = AudioTap(), size = 1600
        tap.keepEverything()
        for start in stride(from: 0, to: sound.count - size, by: size) {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)))
            buffer.frameLength = AVAudioFrameCount(size)
            for i in 0..<size { buffer.floatChannelData![0][i] = sound[start + i] }
            tap.ingest(buffer)
        }
        tap.keepLast(4)
        return tap.hasHeardVoice
    }
    // The same noise in every run, as one in forty sounds like a voice for a moment.
    var dice = Dice(state: 1)
    func noise(_ count: Int) -> [Float] { (0..<count).map { _ in .random(in: -0.1...0.1, using: &dice) } }
    #expect(try !hears(noise(48_000)))
    #expect(try hears(spoken("Hi Jarvis", by: "Samantha") + [Float](repeating: 0, count: 8000)))
    #expect(try !hears(spoken("Hi Jarvis", by: "Samantha") + noise(80_000)))   // long ago
    #expect(try hears(spoken("Hi Jarvis", by: "Samantha").map { $0 * 0.05 } + [Float](repeating: 0, count: 8000)))   // from across the room
}

/// "Hi Jarvis" to "bye" without a button, through the live pipeline, by several speakers. Without Claude. Opt-in: AURAFALL_E2E=1 swift test --filter e2eWakeByName
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eWakeByName() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName) = (false, false, silentClaude.path, true)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    session.phase = .idle
    await Dictation.shared.load()
    Voice.isScreenLocked = { false }
    #expect(await voice.prepare())   // as the app does at launch
    voice.stop()
    voice.waitForName()
    defer {
        settings.wakeByName = false
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.speakReplies, settings.claudePath, settings.wakeName, session.phase) = (nil, true, path, WakeName.standard, .idle)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// Plays it with room noise in real time; returns when `isDone` first held, in seconds after the voice ended.
    /// The microphone also hears the sounds that Aurafall makes when it starts and stops listening.
    func say(_ parts: [(String, silence: Double)], by speaker: String, peak: Float? = nil, until isDone: () -> Bool) async throws -> Double? {
        let (samples, voiceEnd) = try audio(parts, by: speaker), began = Date()
        let gain = peak.map { $0 / max(0.001, samples.map { abs($0) }.max() ?? 0) } ?? 1
        var at: Double?, wasOn = session.micOn, chime: ArraySlice<Float> = []
        for n in 0..<samples.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            if session.micOn != wasOn { (wasOn, chime) = (session.micOn, Chime.samples(session.micOn ? Chime.rising : Chime.falling, rate: 24_000)[...]) }
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] * gain + (chime.popFirst() ?? 0) + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            if at == nil, isDone() { at = Date().timeIntervalSince(began) - voiceEnd }
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return at
    }
    func shown(_ time: Double?) -> String { time.map { String(format: "%+.2f", $0) } ?? "never" }
    // A loud conversation, a soft wake phrase, and a softer dismissal. Don't
    // let a missed wake count as a successful dismissal on a closed mic.
    if ProcessInfo.processInfo.environment["AURAFALL_SOFT_WAKE"] == "1" {
        settings.wakeName = "Jarvis"
        for speaker in ["Samantha", "Daniel", "Karen", "Junior"] {
            let chat = try await say([("We should meet on Tuesday", silence: 1.2)], by: speaker, peak: 0.8) { session.micOn }
            #expect(chat == nil)
            if session.micOn { voice.stop() }
            let woke = try await say([("Hi Jarvis", silence: 1.5)], by: speaker, peak: 0.055) { session.micOn }
            #expect(woke != nil, "Quiet wake by \(speaker)")
            if !session.micOn {
                _ = try await say([("Hi Jarvis", silence: 1.5)], by: speaker, peak: 0.7) { session.micOn }
            }
            try #require(session.micOn)
            let left = try await say([("Bye Jarvis", silence: 1.5)], by: speaker, peak: 0.035) { !session.micOn }
            #expect(left != nil, "Quiet dismissal by \(speaker)")
            print("SOFT", speaker, "hi", shown(woke), "bye", shown(left))
            if session.micOn { voice.stop() }
        }
        return
    }
    var misses = 0
    for (name, speakers) in [("Jarvis", ["Samantha", "Daniel", "Karen", "Junior"]), ("Friday", ["Rishi"])] {
        settings.wakeName = name
        for speaker in speakers {
            #expect(!session.micOn)
            let asked = session.transcript.filter { $0.hasPrefix("You:") }.count
            let chat = try await say([("we should meet on Tuesday and talk about the budget", silence: 1.2)], by: speaker) { session.micOn }
            let woke = try await say([("Hi \(name)", silence: 1.5)], by: speaker) { session.micOn }
            var before = mac.log.count
            let did = try await say([("scroll down", silence: 1.2)], by: speaker) { mac.log.count > before }
            let left = try await say([("bye", silence: 1.5)], by: speaker) { !session.micOn }
            before = mac.log.count
            let both = try await say([("Hey \(name), open Cursor", silence: 1.5)], by: speaker) { mac.log.count > before }   // in one breath
            let again = try await say([("okay thanks, bye \(name)", silence: 1.5)], by: speaker) { !session.micOn }
            print("WAKE\t\(name)\t\(speaker)\tchat \(shown(chat))\thi \(shown(woke))\tscroll \(shown(did))\tbye \(shown(left))\tin one breath \(shown(both))\tbye again \(shown(again))")
            misses += [woke, did, left, both, again].filter { $0 == nil }.count + (chat == nil ? 0 : 1)
            if session.micOn { voice.stop() }
            #expect(session.transcript.filter { $0.hasPrefix("You:") }.count == asked + 2, "\(session.transcript.suffix(6))")   // its own sounds are no requests
        }
    }
    #expect(misses == 0)
    // Dismiss by name alone, then wake again without pressing a button.
    settings.wakeName = "Jarvis"
    for speaker in ["Samantha", "Daniel"] {
        #expect(try await say([("Hi Jarvis", silence: 1.5)], by: speaker) { session.micOn } != nil)
        #expect(try await say([("Bye Jarvis", silence: 1.5)], by: speaker) { !session.micOn } != nil)
    }
    settings.wakeName = "Friday"
    // Locked while someone is talking to it: that isn't done any more, and it stops listening.
    #expect(try await say([("Hi Friday", silence: 1.5)], by: "Rishi") { session.micOn } != nil)
    let before = mac.log.count, asked = session.transcript.count
    Voice.isScreenLocked = { true }
    _ = try await say([("scroll down", silence: 1.5)], by: "Rishi") { false }
    #expect(mac.log.count == before && session.transcript.count == asked && !session.micOn)
    // A locked Mac doesn't listen to anyone, nor does one whose user has left.
    let isUserGone = Away.isUserGone
    defer { Away.isUserGone = isUserGone }
    for (locked, gone) in [(true, false), (false, true)] {
        (Voice.isScreenLocked, Away.isUserGone) = ({ locked }, { gone })
        #expect(try await say([("Hi Friday", silence: 1.5)], by: "Rishi") { session.micOn } == nil)
    }
}

/// A video or people across the room keep talking. Opt-in: AURAFALL_E2E=1 swift test --filter e2eOthersInTheRoom
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eOthersInTheRoom() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, session.phase) = (false, false, silentClaude.path, true, .idle)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    await Dictation.shared.load()
    Voice.isScreenLocked = { false }
    #expect(await voice.prepare())   // as the app does at launch
    voice.stop()
    voice.waitForName()
    defer {
        settings.wakeByName = false
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.speakReplies, settings.claudePath, session.phase) = (nil, true, path, .idle)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    let far = try audio([("So the series isn't really about the war, it is about something more fundamental. Open Safari and look it up. Okay, thanks. Bye. And then she went home.", silence: 0.6),
                         ("The weather will stay dry until Thursday, and temperatures go up again at the weekend.", silence: 0.6)], by: "Daniel").samples
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    var right = 0
    for speaker in ["Samantha", "Karen", "Junior"] {
        let sent = session.transcript.count, near = try audio([("Hi Jarvis", silence: 4), ("scroll down", silence: 5), ("make the text on this page bigger", silence: 5), ("bye", silence: 2)], by: speaker).samples, began = Date()
        var wasOn = 0.0
        for n in 0..<near.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { let at = n * frames + i; buffer.floatChannelData![0][i] = near[at] + far[at % far.count] * 0.1 + Float.random(in: -0.001...0.001) }
            voice.tap.ingest(buffer)
            if session.micOn { wasOn = Double(n * frames) / 24_000 }
            if !session.isFree, n % 40 == 0 { Agent.shared.interrupt(); session.phase = .idle }   // this Claude never answers
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }.map { $0.dropFirst(4).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)).lowercased() }
        print("ROOM\t\(speaker)\t\(requests)\tlistened until \(String(format: "%.1f", wasOn)) of \(near.count / 24_000) s")
        #expect(!requests.contains { $0.contains("safari") || $0.contains("series") || $0.contains("weather") })
        right += ["scroll down", "make the text on this page bigger"].filter(requests.contains).count + (!session.micOn && wasOn > 13 ? 1 : 0)
        if session.micOn { voice.stop() }
    }
    print("ROOM right \(right) of 9")
    #expect(right >= 6)   // over other people's words a few get lost
}

/// How often is the name recognised, and does anything else ever sound like it? Opt-in: AURAFALL_E2E=1 swift test --filter e2eNameIsRecognized
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eNameIsRecognized() async throws {
    let speakers = ["Samantha", "Junior", "Grandpa (English (US))", "Daniel", "Karen", "Moira", "Tessa", "Rishi", "Tara", "Eddy (English (US))", "Flo (English (UK))", "Reed (English (US))", "Shelley (English (US))", "Kathy"]
    let names = ["Jarvis", "Friday", "Nova", "Computer"], talk = Said.all.map(\.words) + ["bye"]
    #expect(await Dictation.shared.load())
    await record(speakers.flatMap { speaker in (names.flatMap { ["Hi \($0)", "Hey \($0), open Cursor"] } + ["bye"]).map { (speaker, 175, $0) } })
    for name in names {
        var right = 0, all = 0
        for speaker in speakers {
            for (words, rest) in [("Hi \(name)", ""), ("Hey \(name), open Cursor", "open cursor")] {
                let heard = await Dictation.shared.transcribe(try spoken(words, by: speaker)) ?? ""
                all += 1
                if WakeName(name).rest(of: heard)?.lowercased() == rest { right += 1 } else { print("NAME missed\t\(speaker)\t\(words)\t→\t\(heard)") }
            }
        }
        print("NAME\t\(name)\t\(right)/\(all)")
        #expect(right * 10 >= all * 8, "\(name)")
    }
    var byes = 0
    for speaker in speakers {
        for words in talk {
            let heard = await Dictation.shared.transcribe(try spoken(words, by: speaker)) ?? ""
            for name in names where WakeName(name).rest(of: heard) != nil { Issue.record("\(name) heard in: \(heard)") }
            if WakeName("Jarvis").isGoodbye(heard) != (words == "bye") { print("BYE wrong\t\(speaker)\t\(words)\t→\t\(heard)") } else if words == "bye" { byes += 1 }
        }
    }
    print("BYE\t\(byes)/\(speakers.count)")
}

@Test func theSecondReadRequiresADirectAddress() {
    let name = WakeName("Jarvis")
    #expect(name.rest(of: "HiJarvis open Notes") == "open Notes")
    for phrase in ["ByeJarvis!", "GoodbyeJarvis", "Bye Jarvis", "Good bye Jervis", "Thanks, bye Jarvis"] {
        #expect(name.isNamedGoodbye(phrase), "\(phrase)")
    }
    for phrase in ["Bye", "Hi Jarvis", "Bye Travis", "write ByeJarvis in the note", "Buy Jarvis coffee", "By Jarvis I mean", "Open Notes, bye Jarvis"] {
        #expect(!name.isNamedGoodbye(phrase), "\(phrase)")
    }
}

@Test func aQuietNameHasHeadroomAndSilenceAroundIt() throws {
    let quiet = [Float](repeating: 0.0005, count: 16000)
    let name = (0..<12000).map { sin(Float($0) * 0.1) * 0.035 }
    let clear = try #require(AudioTap.clearName(in: quiet + name + quiet))
    #expect(clear.first == 0 && clear.last == 0)
    let peak = clear.map { abs($0) }.max() ?? 0
    #expect(peak > 0.3 && peak <= 0.66)
    let loud = name.map { $0 * 15 }
    let retry = try #require(AudioTap.nameRetry(in: loud + quiet + name + quiet))
    #expect(retry.start > loud.count)
    #expect(retry.samples.map { abs($0) }.max() == peak)
    #expect(AudioTap.nameRetry(in: loud + quiet.prefix(3000) + name) == nil)
    #expect(AudioTap.clearName(in: quiet) == nil)
    #expect(AudioTap.clearName(in: [0.5] + quiet) == nil)
    #expect(AudioTap.clearName(in: name + name + name) == nil)
}

@Test func aJoinedDismissalRequiresCorroboration() {
    let name = WakeName("Jarvis")
    #expect(name.confirmsFusedGoodbye("Bajabas.", retry: "Bajadas"))
    #expect(name.confirmsFusedGoodbye("Bijarvis", retry: "Bijarvis."))
    #expect(name.confirmsFusedGoodbye("Vajavas", retry: "Bajabas."))
    #expect(!name.confirmsFusedGoodbye("Vajavas", retry: "Vajavas."))
    for other in ["Bye", "Hi Jarvis", "Bajabas please", "Buy jeans", "Bad Jarvis", ""] {
        #expect(!name.confirmsFusedGoodbye("Bajabas", retry: other))
    }
    #expect(!name.confirmsFusedGoodbye("Bajadas", retry: "Bajadas"))
    #expect(!WakeName("Friday").confirmsFusedGoodbye("Bijarvis", retry: "Bijarvis"))
}

@Test func aQuietDismissalCanUseAnEarlierReadingOfTheSamePause() {
    let name = WakeName("Jarvis")
    #expect(name.confirmsQuietGoodbye(["Baja this", nil, "Bajabas"], retry: "Bajadas"))
    #expect(name.confirmsQuietGoodbye(["Vajavas", "Bajabas", nil], retry: "Vajavas"))
    #expect(!name.confirmsQuietGoodbye(["Bajabas", nil, "Bajabas"], retry: "Buy jeans"))
    #expect(!name.confirmsQuietGoodbye(["Bajadas", nil, nil], retry: "Bajadas"))
}

@MainActor @Test func itsOwnHiIsNoRequest() {
    for text in ["Hi.", "Hey!", "High.", " hello ", "Hi, hi.", ""] { #expect(Voice.withoutGreeting(text) == "", "\(text)") }
    for (heard, said) in [("Hi, scroll down.", "scroll down."), ("Hey open Chrome", "open Chrome"), ("High. What's on my screen?", "What's on my screen?"), ("history of Rome", "history of Rome"), ("highlight this", "highlight this")] {
        #expect(Voice.withoutGreeting(heard) == said, "\(heard)")
    }
}

/// It answers "Hi Jarvis" with "Hi!", hears whoever goes on talking at that very moment, and never takes its own voice for a request.
/// Opt-in: AURAFALL_E2E=1 swift test --filter e2eSaysHiBack
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSaysHiBack() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, settings.wakeName, Speaker.volume) = (false, true, silentClaude.path, true, "Jarvis", 0)
    let mac = PretendMac(), locked = Voice.isScreenLocked, gone = Away.isUserGone
    Tools.standIn = { await mac.run($0, $1) }
    session.phase = .idle
    await Dictation.shared.load()
    await NaturalVoice.shared.load()
    (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { false })
    #expect(await voice.prepare())
    voice.stop()
    voice.waitForName()
    defer {
        settings.wakeByName = false
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.claudePath, session.phase, Speaker.volume, Voice.isScreenLocked, Away.isUserGone) = (nil, path, .idle, 1, locked, gone)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    var hi: [Float] = []
    for try await part in NaturalVoice.shared.synthesize(Voice.greeting, voice: NaturalVoice.voices[0].id) { hi += part }
    hi = NaturalVoice.withoutLead(hi.reversed()).reversed()
    var lasts: [Double] = []
    for _ in 0..<4 {
        let start = Date()
        Speaker.shared.greet()
        #expect(await AppControl.waitUntil(5) { !Speaker.shared.isSpeaking })
        lasts.append(Date().timeIntervalSince(start))
    }
    let hiAfter = Int((lasts.sorted()[1] - 0.25) * 24_000) - hi.count   // it ends that long before the microphone is free again
    print("HI lasts \(lasts) s, \(Double(hi.count) / 24_000) s of it voice")
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    var misses = 0
    for speaker in ["Samantha", "Daniel", "Karen"] {
        for (gap, words) in [(4.0, ""), (0.3, "scroll down"), (0.6, "scroll down"), (0.8, "make the text on this page bigger"), (1.0, "scroll down"), (1.2, "make the text on this page bigger"), (1.6, "scroll down")] {
            Agent.shared.interrupt()
            session.phase = .idle
            let sent = session.transcript.count, done = mac.log.count
            let said = words.isEmpty ? [("Hi Jarvis", silence: gap)] : [("Hi Jarvis", silence: gap), (words, silence: 2.5)], (samples, _) = try audio(said, by: speaker), began = Date()
            var hiAt: Int?, greetings = 0, wasSpeaking = false
            for n in 0..<samples.count / frames {
                if Speaker.shared.isSpeaking != wasSpeaking { wasSpeaking.toggle(); if wasSpeaking { greetings += 1; hiAt = n * frames + hiAfter } }
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames {   // the worst case: nothing is known of how the speakers sound in this room
                    let at = n * frames + i, echo = hiAt.map { hi.indices.contains(at - $0) ? hi[at - $0] * 0.4 : 0 } ?? 0
                    buffer.floatChannelData![0][i] = samples[at] + echo + Float.random(in: -0.002...0.002)
                }
                voice.tap.ingest(buffer)
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }.map { $0.dropFirst(5).lowercased().trimmingCharacters(in: .punctuationCharacters) }
            let isRight = words.isEmpty ? greetings == 1 && requests.isEmpty && session.micOn && mac.log.count == done : requests == [words] && greetings <= 1
            print("HI\t\(speaker)\tgap \(gap)\t\(isRight ? "right" : "WRONG")\tgreetings \(greetings)\trequests \(requests)\tactions \(mac.log.count - done) mic \(session.micOn)")
            if gap > 2 || gap < 0.5 { #expect(isRight) } else { misses += isRight ? 0 : 1 }   // the others talk at the same time
            #expect(!requests.contains { ["", "hi", "hey"].contains($0) })
            if session.micOn { voice.stop() }
            voice.waitForName()
            try await Task.sleep(for: .milliseconds(300))
        }
    }
    #expect(misses <= 4)   // of 15
}

extension SharedAgentTests {
    /// Only whoever says bye at the Mac hears it back, and nothing talks over it.
    @MainActor @Test func itSaysByeBack() async throws {
        let session = Session.shared, speaker = Speaker.shared, settings = AppSettings.shared, before = (settings.speakReplies, settings.greetsBack, settings.listeningSounds)
        let origin = PhoneLink.shared.origin, locked = Voice.isScreenLocked, gone = Away.isUserGone, chime = session.playChime
        var sounds: [Bool] = []
        session.playChime = { sounds.append($0) }
        (settings.speakReplies, settings.greetsBack, settings.listeningSounds, Speaker.volume, Voice.isScreenLocked, Away.isUserGone) = (true, true, true, 0, { false }, { false })
        defer {
            speaker.stop()
            session.stop()
            (settings.speakReplies, settings.greetsBack, settings.listeningSounds) = before
            (Speaker.volume, Voice.isScreenLocked, Away.isUserGone, PhoneLink.shared.origin, session.playChime) = (1, locked, gone, origin, chime)
        }
        func says(_ leave: () -> Void) -> Bool {
            (session.phase, session.isOpen, session.micOn, sounds) = (.idle, true, true, [])
            sounds = []
            leave()
            defer { speaker.stop() }
            #expect(!session.isOpen && !session.micOn)
            return speaker.isSayingGoodbye
        }
        for text in ["Bye", "Bye Jarvis"] {
            #expect(says { session.submit(text, isSpokenHere: true) } && sounds.isEmpty, "\(text)")   // instead of the sound
            #expect(!says { session.submit(text) } && sounds == [false], "typed: \(text)")
            #expect(!says { session.submit(text, from: UUID()) }, "from a phone: \(text)")
        }
        #expect(!says { session.stop() } && !says { session.leave() })
        settings.greetsBack = false
        #expect(!says { session.leave(aloud: true) } && sounds == [false])
        settings.greetsBack = true
        Voice.isScreenLocked = { true }
        #expect(!says { session.leave(aloud: true) })
        Voice.isScreenLocked = { false }

        // It counts as a no, as before.
        PhoneLink.shared.origin = nil
        let answer = Task { await session.confirm("Send it", seconds: 30) }
        #expect(await AppControl.waitUntil(2) { if case .confirming = session.phase { true } else { false } })
        session.leave(aloud: true)
        #expect(await answer.value == false && speaker.isSayingGoodbye)

        // "Open Notes, bye Jarvis": the reply waits for the "bye", unless everything is stopped.
        speaker.say("Notes is open.", here: true)
        #expect(speaker.isSayingGoodbye)
        #expect(await AppControl.waitUntil(8) { speaker.isSpeaking && !speaker.isSayingGoodbye })
        speaker.stop()
        session.leave(aloud: true)
        speaker.say("Notes is open.", here: true)
        speaker.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!speaker.isSpeaking)
    }
}

/// "Bye Jarvis" is answered once, also while work goes on and the bar counts as open, and its own voice in the microphone changes nothing.
/// Opt-in: AURAFALL_E2E=1 swift test --filter e2eSaysByeBack
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSaysByeBack() async throws {
    let session = Session.shared, voice = Voice.shared, speaker = Speaker.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, settings.wakeName, Speaker.volume) = (false, true, silentClaude.path, true, "Jarvis", 0)
    let mac = PretendMac(), locked = Voice.isScreenLocked, gone = Away.isUserGone
    Tools.standIn = { await mac.run($0, $1) }
    session.phase = .idle
    await Dictation.shared.load()
    await NaturalVoice.shared.load()
    (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { false })
    #expect(await voice.prepare())
    voice.stop()
    voice.waitForName()
    defer {
        settings.wakeByName = false
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.claudePath, session.phase, Speaker.volume, Voice.isScreenLocked, Away.isUserGone) = (nil, path, .idle, 1, locked, gone)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    var bye: [Float] = []
    for try await part in NaturalVoice.shared.synthesize(Voice.farewell, voice: NaturalVoice.voices[0].id) { bye += part }
    print("BYE lasts \(Double(bye.count) / 24_000) s")
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// How often it said bye, and how long after the voice had ended the microphone was off.
    func say(_ words: String, by who: String, silence: Double) async throws -> (byes: Int, offAt: Double?) {
        let (samples, voiceEnd) = try audio([(words, silence: silence)], by: who), began = Date()
        var byes = 0, was = speaker.isSayingGoodbye, echo: ArraySlice<Float> = [], offAt: Double?
        for n in 0..<samples.count / frames {
            if speaker.isSayingGoodbye != was { was.toggle(); if was { byes += 1; echo = bye[...] } }
            if offAt == nil, !session.micOn { offAt = Date().timeIntervalSince(began) - voiceEnd }
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + (echo.popFirst() ?? 0) * 0.4 + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return (byes, offAt)
    }
    for who in ["Samantha", "Daniel", "Karen"] {
        for isWorking in [false, true] {
            session.phase = .idle
            _ = try await say("Hi Jarvis", by: who, silence: 2.5)
            #expect(session.micOn, "\(who)")
            let sent = session.transcript.count
            if isWorking { session.phase = .acting("Working") }
            // Karen's "Bye Jarvis" alone is misheard as "Bajavas", whether or not it says bye back.
            let (byes, offAt) = try await say(who == "Karen" ? "Okay thanks, bye Jarvis" : "Bye Jarvis", by: who, silence: 4)
            let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }
            print("BYE\t\(who)\tworking \(isWorking)\tsaid \(byes)x\tmic off after \(offAt.map { String(format: "%.2f", $0) } ?? "never")\trequests \(Array(requests))")
            #expect(byes == 1 && !session.micOn && requests.isEmpty && session.isWorking == isWorking, "\(who), working \(isWorking)")
            if session.micOn { voice.stop() }
            voice.waitForName()
        }
    }
}

@Test func itsNameAloneIsNoRequest() {
    let jarvis = WakeName("Jarvis")
    for text in ["Hey Jarvis", "Jarvis.", "Jarvis?", "Javis", "Jarvis, Jarvis!", "Hi Jarvis. Hey Jarvis."] { #expect(jarvis.isAlone(text), "\(text)") }
    for text in ["Jarvis, open Notes", "Hey", "open Jarvis", "service", "", "Hey Marvin"] { #expect(!jarvis.isAlone(text), "\(text)") }
    for text in ["Hey Jar", "Hey, J", "Hi Jarv", "Jar", "Hi Jarvis"] { #expect(jarvis.isBeginning(text), "\(text)") }
    for text in ["Hey", "Hey, join the meeting", "J", "Jarring", "Open Notes", "Hey January", ""] { #expect(!jarvis.isBeginning(text), "\(text)") }
    #expect(WakeName("Iron Man").isBeginning("hey iron") && WakeName("Iron Man").isAlone("iron man"))
}

/// Called again while it is already awake, it answers again, sends nothing and leaves nothing in the bar. Opt-in: AURAFALL_E2E=1 swift test --filter e2eNameWhileAwake
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eNameWhileAwake() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, settings.wakeName, Speaker.volume) = (false, true, silentClaude.path, true, "Jarvis", 0)
    let mac = PretendMac(), locked = Voice.isScreenLocked, gone = Away.isUserGone
    Tools.standIn = { await mac.run($0, $1) }
    (session.phase, session.input) = (.idle, "")
    await Dictation.shared.load()
    await NaturalVoice.shared.load()
    (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { false })
    #expect(await voice.prepare())
    voice.stop()
    voice.waitForName()
    defer {
        settings.wakeByName = false
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.claudePath, session.phase, Speaker.volume, Voice.isScreenLocked, Away.isUserGone, session.input) = (nil, path, .idle, 1, locked, gone, "")
        try? FileManager.default.removeItem(at: silentClaude)
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// Returns how often it said hi, and everything that stood in the bar meanwhile.
    func say(_ words: String, silence: Double, by speaker: String) async throws -> (greetings: Int, shown: [String]) {
        let samples = try audio([(words, silence: silence)], by: speaker).samples, began = Date()
        var shown: [String] = [], greetings = 0, wasSpeaking = Speaker.shared.isSpeaking
        for n in 0..<samples.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            if !session.input.isEmpty, shown.last != session.input { shown.append(session.input) }
            if Speaker.shared.isSpeaking != wasSpeaking { wasSpeaking.toggle(); greetings += wasSpeaking ? 1 : 0 }
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return (greetings, shown)
    }
    var answered = 0
    for speaker in ["Samantha", "Daniel", "Karen"] {
        let sent = session.transcript.count
        #expect(try await say("Hi Jarvis", silence: 3, by: speaker).greetings == 1)
        for time in 1...3 {
            let (greetings, shown) = try await say("Hey Jarvis", silence: 3, by: speaker)
            print("AWAKE\t\(speaker) \(time)\tgreetings \(greetings)\tshown \(shown)\tleft “\(session.input)”")
            answered += greetings
            #expect(session.micOn && session.input.isEmpty)
        }
        Speaker.shared.say("This is a reply.", here: true)
        #expect(Speaker.shared.isSpeaking)   // nothing left behind keeps it quiet
        Speaker.shared.stop()
        let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }
        #expect(requests.isEmpty, "\(requests)")
        // What is asked for in the same breath is still done.
        let before = mac.log.count
        _ = try await say("Hey Jarvis, scroll down", silence: 2.5, by: speaker)
        #expect(mac.log.count > before, "\(speaker)")
        voice.stop()
        voice.waitForName()
        try await Task.sleep(for: .milliseconds(400))
    }
    print("AWAKE\tanswered \(answered) of 9")
    #expect(answered >= 8)
}

@Test func isolationKeepsTheLatestTurnAndRejectsDistantTails() throws {
    func sound(_ frames: Int, _ level: Float) -> [Float] {
        [Float](repeating: level, count: frames * AudioTap.frame)
    }
    let greeting = sound(32, 0.15), far = sound(20, 0.015), pause = sound(50, 0)
    #expect(AudioTap.hasDistantTail(greeting + far))
    let isolated = try #require(AudioTap.closeRequest(greeting + far))
    #expect(isolated.suffix(AudioTap.frame * 12).allSatisfy { $0 == 0 })
    #expect(isolated[AudioTap.frame * 10] == greeting[AudioTap.frame * 10])
    #expect(AudioTap.closeRequest(greeting + far + greeting) == nil)
    #expect(!AudioTap.hasDistantTail(greeting + far + sound(4, 0.08)))
    #expect(!AudioTap.hasDistantTail(sound(1, 0.6) + far + far))
    #expect(AudioTap.latestOnset(AudioTap.levels(greeting + pause + far)) == greeting.count + pause.count - AudioTap.onset)
    #expect(AudioTap.latestOnset(AudioTap.levels(greeting + sound(18, 0) + far)) == 0)
}

@Test func isolationOnlyRetriesPlausibleQuietFarewells() throws {
    let name = WakeName("Jarvis")
    #expect(name.needsNameCheck(["Bajajas.", nil]))
    #expect(name.isNameAlone("Jarvis.") && name.isNameAlone("Javis"))
    for phrase in ["Buy jeans", "Bye Jarvis open Notes", "Bajadas please", "Bad Jarvis", "Hi Jarvis", "JavaScript", ""] {
        #expect(!name.needsNameCheck([phrase]))
        #expect(!name.isNameAlone(phrase))
    }
    #expect(!WakeName("Friday").needsNameCheck(["Bajavas"]))
    func sound(_ frames: Int, _ level: Float) -> [Float] {
        [Float](repeating: level, count: frames * AudioTap.frame)
    }
    let clip = sound(10, 0.03) + sound(2, 0.001) + sound(20, 0.012) + sound(10, 0)
    let suffix = try #require(AudioTap.nameAfterFarewell(in: clip))
    #expect(abs((suffix.max() ?? 0) - 0.12) < 0.001)
    #expect(AudioTap.nameAfterFarewell(in: sound(40, 0.015)) == nil)
    #expect(AudioTap.nameAfterFarewell(in: []) == nil)
}

/// Somebody else talks without end and only the owner counts: how much work that is, and whether the owner is still heard. Opt-in: AURAFALL_E2E=1 swift test --filter e2eOthersCostLittle
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eOthersCostLittle() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, before = VoiceCheck.shared, check = try await ownersCheck()
    VoiceCheck.shared = check
    (settings.onlyMyVoice, settings.wakeByName, settings.speakReplies, session.phase) = (true, true, false, .idle)
    (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { false })
    defer {
        (settings.onlyMyVoice, settings.wakeByName, settings.speakReplies, VoiceCheck.shared) = (false, false, true, before)
        voice.stop()
        for profile in check.profiles { try? check.forget(profile) }
    }
    #expect(await Dictation.shared.load())
    #expect(await voice.prepare())
    voice.stop()
    voice.waitForName()
    let far = try audio([("So the series isn't really about the war, it is about something more fundamental.", silence: 0.4), ("And then she went home, because nobody had told her what happened.", silence: 0.3),
                         ("The weather will stay dry until Thursday, and temperatures go up again at the weekend.", silence: 0.5)], by: "Daniel").samples
    let call = try audio([("Hi Jarvis", silence: 0)], by: "Samantha").samples   // whose voice ownersCheck() knows
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 2400
    func work() -> Double { var use = rusage(); getrusage(RUSAGE_SELF, &use); return Double(use.ru_utime.tv_sec + use.ru_stime.tv_sec) + Double(use.ru_utime.tv_usec + use.ru_stime.tv_usec) / 1e6 }
    var at = 0
    /// Plays the talk in real time, with the owner calling over it if asked to. True as soon as the bar listens.
    func play(_ seconds: Double, calling: Bool) async throws -> Bool {
        let began = Date()
        for n in 0..<Int(seconds * 24_000) / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames {
                let own = n * frames + i
                buffer.floatChannelData![0][i] = far[at % far.count] * 0.4 + (calling && call.indices.contains(own) ? call[own] : 0) + Float.random(in: -0.001...0.001)
                at += 1
            }
            voice.tap.ingest(buffer)
            if session.micOn { return true }
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return false
    }
    _ = try await play(4, calling: false)   // the models load
    let start = work()
    #expect(try await !play(25, calling: false), "nobody called it")
    let share = (work() - start) / 25
    var heard = 0
    for _ in 0..<16 {
        if try await play(5, calling: true) { heard += 1; voice.stop(); voice.waitForName() }
        _ = try await play(1.3, calling: false)
    }
    print(String(format: "OTHERS %.1f %% of a core, called %d of 16", share * 100, heard))
    #expect(heard >= 10)
}
