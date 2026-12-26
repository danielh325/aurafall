import Accelerate
import AVFoundation
import Foundation
import Testing
@testable import Aurafall

/// Something a developer says to Aurafall all day, and how to tell it was understood.
struct Said: Sendable {
    let words: String
    let isUnderstood: @MainActor @Sendable (String) -> Bool

    /// Done at once, without Claude.
    static func instant(_ words: String, _ routes: [QuickRoute]) -> Said { Said(words: words) { heard in QuickRoute.chain(heard, inBrowser: true, appNamed: app) == routes } }
    /// For Claude, which needs these words (each a regular expression) to be right.
    static func request(_ words: String, _ needed: String...) -> Said {
        Said(words: words) { heard in needed.allSatisfy { heard.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } }
    }
    @MainActor static func app(_ name: String) -> String? {
        AppControl.bestName(name, among: ["ChatGPT", "Claude", "Cursor", "Terminal", "Notes", "Slack", "Google Chrome", "Visual Studio Code", "Xcode"])
    }

    static let all: [Said] = [
        .instant("open ChatGPT", [.openApp("ChatGPT")]),
        .instant("open Claude", [.openApp("Claude")]),
        .instant("switch to Cursor", [.openApp("Cursor")]),
        .instant("open local host three thousand", [.openURL(URL(string: "http://localhost:3000")!)]),
        .instant("open VS Code", [.openApp("Visual Studio Code")]),
        .instant("open Supabase", [.openURL(URL(string: "https://supabase.com/dashboard")!)]),
        .instant("open GitHub", [.openURL(URL(string: "https://github.com")!)]),
        .instant("open a new tab", [.press("cmd+t", done: "New tab.")]),
        .instant("scroll down", [.scroll(ComputerControl.pageScroll)]),
        .instant("undo that", [.press("cmd+z", done: "Undid that.")]),
        .instant("open the terminal and then go to Chrome", [.openApp("Terminal"), .openApp("Google Chrome")]),
        Said(words: "stop") { Voice.isStopCommand($0) },
        .request("ask ChatGPT to explain this error in simple words", "chatgpt", "explain", "error"),
        .request("tell Claude Code to run the tests and fix whatever fails", "claude code", "test", "fix"),
        .request("ask Codex to review my last commit", "codex", "review", "commit"),
        .request("open the pull request on GitHub and tell me if the checks passed", "pull request", "github", "check'?s? pass"),
        .request("commit everything with the message fix login and push it", "commit", "fix(ed)? log ?-?in", "push"),
        .request("open Cursor and ask the chat to add a dark mode button", "cursor", "chat", "dark mode", "button"),
        .request("go back to Claude Code and say yes", "claude code", "yes"),
        .request("ask Claude and ChatGPT the same question", "claude", "chatgpt", "same question"),
        .request("copy the error and paste it into Claude", "copy", "error", "claude"),
        .request("create a new branch called dark mode", "new branch", "dark mode"),
        .request("check if the last deploy on Vercel worked", "deploy", "vercel"),
    ]
}

/// What the room and the microphone do to a voice, at 16 kHz.
enum Room: String, CaseIterable {
    case clean, quiet = "quiet voice", fan = "loud fan", people = "people talking", headset = "Bluetooth headset", echo = "echoing room"

    func apply(_ voice: [Float], others: [Float]) -> [Float] {
        let loudness = Self.loudness(voice)
        switch self {
        case .clean: return voice
        case .quiet: return voice.map { $0 * 0.08 + .random(in: -0.0008...0.0008) }
        case .fan:   // low-pass noise, 10 dB below the voice
            var low: Float = 0
            let noise = voice.map { _ in low += 0.12 * (.random(in: -1...1) - low); return low }
            let gain = loudness / Self.loudness(noise) * 0.316
            return zip(voice, noise).map { $0 + $1 * gain }
        case .people:   // 10 dB below the voice
            let gain = loudness / Self.loudness(others) * 0.316
            return voice.indices.map { voice[$0] + others[$0 % others.count] * gain }
        case .headset:   // 8 kHz, as when AirPods use their own microphone
            return voice.indices.map { i in let at = i & ~1; return (voice[at] + voice[min(at + 1, voice.count - 1)]) / 2 }
        case .echo:   // half a second of reverberation
            let tail = Int(0.5 * 16_000)
            var response = (0..<tail).map { Float.random(in: -1...1) * 0.045 * exp(-6.9 * Float($0) / Float(tail)) }
            response[0] = 1
            let padded = [Float](repeating: 0, count: tail - 1) + voice
            var out = [Float](repeating: 0, count: voice.count)
            vDSP_conv(padded, 1, response.reversed(), 1, &out, 1, vDSP_Length(voice.count), vDSP_Length(tail))
            return out
        }
    }
    private static func loudness(_ x: [Float]) -> Float { max(1e-6, vDSP.rootMeanSquare(x)) }
}

/// A few at a time, as each takes the Mac a second or more.
func record(_ clips: [(voice: String, rate: Int, words: String)]) async {
    await withTaskGroup(of: Void.self) { group in
        for (i, clip) in clips.enumerated() {
            if i >= 4 { await group.next() }
            group.addTask { _ = try? spoken(clip.words, by: clip.voice, rate: clip.rate) }
        }
    }
}

@MainActor @Test func namesAreHeardRight() {
    for (heard, meant) in [
        ("Tell clawed code to run the tests", "Tell Claude Code to run the tests"), ("ask cloud code to fix it", "ask Claude Code to fix it"),
        ("Open clawed.", "Open Claude."), ("Open cloud", "Open Claude"), ("Ask cloud and chat GPT the same question", "Ask Claude and ChatGPT the same question"),
        ("Ask Chad GFT to explain this", "Ask ChatGPT to explain this"), ("Open shut GPT", "Open ChatGPT"), ("Ask codecs to review my last commit", "Ask Codex to review my last commit"),
        ("Check if the last deploy on Versal worked.", "Check if the last deploy on Vercel worked."), ("Open Jit Hub.", "Open GitHub."), ("Open super base", "Open Supabase"), ("Open Zooper Base.", "Open Supabase."), ("Open versus code", "Open VS Code"),
        ("Go back to clone code and say yes", "Go back to Claude Code and say yes"), ("Tell clock code to run it", "Tell Claude Code to run it"), ("OpenChat GPT", "Open ChatGPT"),
        ("paste it into claws.", "paste it into Claude."), ("paste it into claw", "paste it into Claude"), ("Tell close code to run it", "Tell Claude Code to run it"), ("the last deploy on vessel worked", "the last deploy on Vercel worked"),
        ("Open nodes.", "Open Notes."), ("open nodes and write milk", "open Notes and write milk"), ("Open Supobase", "Open Supabase"), ("Show my open Pool Requests", "Show my open pull Requests"),
    ] { #expect(HeardNames.correct(heard) == meant) }
    for plain in ["Back it up to the cloud", "Open the cloud console", "Open cloud storage settings", "Open Google Cloud", "Install the video codecs", "Close code", "Find a universal charger",
                  "Get up at seven", "Is the store closed", "Rename it to cloud sync", "Open closed issues", "Ask Claude to look at the clouds", "Use code to do it", "Open clock", "Open the clock app", "Write clean code", "Look at the client code", "Close code and open Notes", "Clone code from GitHub", "Track the vessel", "Ask Cloe to review it", "Tell Clover about it", "Open Cloudflare", "Open the nodes panel", "Restart both nodes", "Open the pool"] {
        #expect(HeardNames.correct(plain) == plain)
    }
    #expect(Said.app("chat GPT") == "ChatGPT" && Said.app("VS code") == "Visual Studio Code" && Said.app("x code") == "Xcode" && Said.app("chrome") == "Google Chrome" && Said.app("...") == nil)
}

/// Are everyday requests understood whoever says them, how fast, and where? Opt-in: AURAFALL_E2E=1 swift test --filter e2eVoicesAndRooms
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eVoicesAndRooms() async throws {
    // Voices of other languages read English by their own spelling rules: far worse than a person with that accent.
    let native = ["Samantha", "Junior", "Grandpa (English (US))", "Daniel", "Karen", "Moira", "Tessa"], indian = ["Rishi", "Tara"]
    let foreign = ["Yuna", "Kyoko", "Tingting", "Linh", "Lekha", "Thomas", "Anna", "Mónica", "Luciana", "Alice", "Milena", "Yelda", "Xander", "Zosia"]
    var jobs: [(group: String, voice: String, rate: Int, room: Room)] = []
    jobs += native.map { ("native", $0, 175, .clean) } + indian.map { ("indian", $0, 175, .clean) }
    jobs += ["Eddy (English (UK))", "Flo (English (US))", "Reed (English (UK))", "Sandy (English (US))", "Grandma (English (UK))", "Rocko (English (US))", "Kathy", "Fred"].map { ("robotic", $0, 175, .clean) }
    // Never used to choose the corrections, so these show how well they carry over.
    jobs += ["Eddy (English (US))", "Flo (English (UK))", "Reed (English (US))", "Sandy (English (UK))", "Grandma (English (US))", "Rocko (English (UK))", "Shelley (English (US))", "Ralph"].map { ("new", $0, 175, .clean) }
    jobs += foreign.map { ("foreign", $0, 175, .clean) }
    for voice in ["Samantha", "Daniel", "Rishi", "Junior"] {
        jobs += [("fast", voice, 260, .clean), ("slow", voice, 110, .clean)] + Room.allCases.dropFirst().map { ($0.rawValue, voice, 175, $0) }
    }
    if let only = ProcessInfo.processInfo.environment["AURAFALL_VOICES"]?.components(separatedBy: ",") { jobs.removeAll { !only.contains($0.group) } }
    #expect(await Dictation.shared.load())
    await record(jobs.flatMap { job in Said.all.map { (job.voice, job.rate, $0.words) } })
    let others = try spoken("so I said we should meet on Tuesday and she wanted to bring the whole team along for lunch because the office was closed", by: "Moira")
    var score: [String: (right: Int, all: Int)] = [:], byVoice: [String: (right: Int, all: Int)] = [:]
    for job in jobs {
        for said in Said.all {
            let recording = try spoken(said.words, by: job.voice, rate: job.rate)
            guard recording.count > 3_000 else { Issue.record("\(job.voice) isn't installed"); break }
            let heard = await Dictation.shared.transcribe(job.room.apply(recording, others: others)) ?? ""
            let right = said.isUnderstood(heard)
            score[job.group, default: (0, 0)].all += 1; score[job.group]!.right += right ? 1 : 0
            if job.room == .clean, job.rate == 175 { byVoice[job.voice, default: (0, 0)].all += 1; byVoice[job.voice]!.right += right ? 1 : 0 }
            if !right { print("MISHEARD\t\(job.group)\t\(job.voice)\t\(said.words)\t→\t\(heard)") }
        }
    }
    for (group, s) in score.sorted(by: { $0.key < $1.key }) { print("UNDERSTOOD\t\(group)\t\(s.right)/\(s.all)") }
    print("BYVOICE", byVoice.sorted { $0.value.right < $1.value.right }.map { "\($0.key) \($0.value.right)" }.joined(separator: ", "))
}

/// People stop to think in the middle of a sentence. The whole live pipeline, without Claude: is it still one request? Opt-in: AURAFALL_E2E=1 swift test --filter e2eHesitantSpeakers
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eHesitantSpeakers() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath) = (false, false, silentClaude.path)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    await Dictation.shared.load()
    defer { voice.stop(); Agent.shared.interrupt(); (Tools.standIn, settings.speakReplies, settings.claudePath, session.phase) = (nil, true, path, .idle); try? FileManager.default.removeItem(at: silentClaude) }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    for (first, thinks, second) in [("ask ChatGPT", 1.2, "what this error means"), ("tell Claude Code to", 1.3, "run the tests again"), ("commit everything with the message", 1.1, "fix login"),
                                    ("open Cursor", 0.45, "and ask the chat to add a dark mode button")] {
        for speaker in ["Samantha", "Rishi", "Daniel"] {
            Agent.shared.interrupt()
            session.phase = .idle
            #expect(await voice.prepare())
            session.micOn = true
            let sent = session.transcript.count, (samples, _) = try audio([(first, silence: thinks), (second, silence: 2)], by: speaker), began = Date()
            for n in 0..<samples.count / frames {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + Float.random(in: -0.002...0.002) }
                voice.tap.ingest(buffer)
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }
            print("HESITANT\t\(speaker)\t\(first) … \(second)\t→\t\(Array(requests))")
            // "Open Cursor" is done at once; the rest then continues it.
            #expect(requests.count == 1 || first == "open Cursor" && requests.count == 2)
        }
    }
}
