import Foundation
import IrohLib
import Testing
@testable import Aurafall

extension SharedAgentTests {
    /// The real web app in a real (headless) browser with a fed microphone, against the real server, speech model and Kokoro; only Claude and the Mac's apps are pretend.
    /// Needs Bun, which gets Playwright by itself, and once: bunx playwright@1.65.2 install --only-shell chromium
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2ePhoneApp   (AURAFALL_SHOTS=folder keeps pictures of the app)
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2ePhoneApp() async throws {
        let bun = try #require(["\(NSHomeDirectory())/.bun/bin/bun", "/opt/homebrew/bin/bun", "/usr/local/bin/bun"].first(where: FileManager.default.isExecutableFile), "Install Bun first: https://bun.sh")
        try await serve { base, _ in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bun)
            p.arguments = ["run", Self.repo.appendingPathComponent("scripts/test-phone.mjs").path, base]
            return p
        }
    }

    /// The Android app's own network code (RealMacTest.kt) against the same server, so that the two can't drift apart.
    /// Needs a JDK and the Android command-line tools. Opt-in: AURAFALL_E2E=1 swift test --filter e2eAndroidApp
    /// Once through Tailscale's door and once without it. AURAFALL_RELAY=1 has the second one found by iroh's relays, as from anywhere, and not only on this Mac.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"), arguments: [false, true])
    func e2eAndroidApp(isDirect: Bool) async throws {
        try await serve(isDirect: isDirect) { base, code in
            let p = Process(), folder = Self.repo.appendingPathComponent("Android/Jarvis")
            (p.executableURL, p.currentDirectoryURL) = (folder.appendingPathComponent("gradlew"), folder)
            p.arguments = ["testDebugUnitTest", "--tests", "*RealMacTest", "--rerun", "--console=plain"]
            let sdk = ["ANDROID_HOME": NSHomeDirectory() + "/Library/Android/sdk"]
            p.environment = sdk.merging(ProcessInfo.processInfo.environment) { $1 }.merging(isDirect ? ["AURAFALL_LINK": base] : ["AURAFALL_MAC": base, "AURAFALL_CODE": code]) { $1 }
            return p
        }
    }

    /// The same with the iPhone app's network code (RealMacTests.swift). Needs an iPhone simulator.
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2eIOSApp   (AURAFALL_SIMULATOR=name if it isn't called iPhone 17)
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eIOSApp() async throws {
        let speech = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: speech) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", speech.path, "--data-format=LEI16@16000", "Tell Sam I'm running late"]
        try say.run()
        say.waitUntilExit()
        try await serve { base, code in
            let p = Process(), environment = ProcessInfo.processInfo.environment
            if environment["AURAFALL_IOS_HOST"] == "1" {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
                p.arguments = ["test", "--package-path", Self.repo.appendingPathComponent("build/store/native").path,
                               "--skip-build", "--filter", "RealMacTests"]
                p.environment = environment.merging(["AURAFALL_MAC": base, "AURAFALL_CODE": code, "AURAFALL_SPEECH": speech.path]) { $1 }
                return p
            }
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
            p.arguments = ["test", "-project", Self.repo.appendingPathComponent("iOS/Jarvis.xcodeproj").path, "-scheme", "Jarvis",
                           "-destination", "platform=iOS Simulator,name=\(environment["AURAFALL_SIMULATOR"] ?? "iPhone 17")", "-only-testing:JarvisTests/RealMacTests"]
            p.environment = environment.merging(["TEST_RUNNER_AURAFALL_MAC": base, "TEST_RUNNER_AURAFALL_CODE": code, "TEST_RUNNER_AURAFALL_SPEECH": speech.path]) { $1 }
            return p
        }
    }

    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardizedFileURL

    /// Runs a phone app's test, which gets the server's address and a code, and expects it to end well.
    @MainActor private func serve(isDirect: Bool = false, _ app: (_ base: String, _ code: String) -> Process) async throws {
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, mac = PretendMac(), port = link.server.port
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil; scene.end() }
        #expect(await Dictation.shared.load())
        await NaturalVoice.shared.load()
        #expect(NaturalVoice.shared.state == .ready)
        (link.hear, link.voice) = ({ await Dictation.shared.transcribe($0) }, PhoneLink.kokoro)

        // Plays Claude: thinks a little, asks before it sends something, and says what it did.
        let claude = Task {
            var seen = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard scene.requests.count > seen, session.phase == .thinking else { continue }
                seen = scene.requests.count
                let request = scene.requests[seen - 1].lowercased(), turn = scene.agent.turn
                if await AppControl.waitUntil(request.contains("slow") ? 30 : 0.8, { turn != scene.agent.turn }) { continue }   // stopped
                if request.contains("sam") {
                    let isYes = await session.confirm("Send “Running late, start without me” to Sam", seconds: 1)
                    scene.claudeReplies(isYes ? "I told Sam you're running late." : "Okay, I didn't send it.")
                } else if request.contains("report") {
                    let answer = await session.ask("There are two reports. The one from May or the one from June?")
                    scene.claudeReplies("I opened the report. You said: \(answer)")
                } else if request.contains("background") {
                    link.phones.all.forEach { link.enqueue(AgentAlert(text: "The tests passed.", language: .en), for: $0.id) }
                    scene.claudeReplies("The tests are running.")
                } else { scene.claudeReplies("I wrote a short poem about the rain and put it in Notes.") }
            }
        }
        defer { claude.cancel() }

        // The browser script prints what it wants to happen at the Mac, and reads back a line.
        func act(_ command: String) async throws -> String {
            switch command {
            case "code": link.phones.newCode(); return link.phones.code!.text
            case "requests": return String(decoding: try JSONSerialization.data(withJSONObject: scene.requests), as: UTF8.self)
            case "phones": return "\(link.phones.all.count)"
            case "remove": link.phones.all.forEach { link.remove($0.id) }; return "ok"
            case "hoarse": link.voice = { nil }; return "ok"
            case "well": link.voice = PhoneLink.kokoro; return "ok"
            case "leave": link.server.stop(); return "ok"
            case "return": try await link.server.start(port: port); return "ok"
            default: return "unknown"
            }
        }
        let direct = link.direct, secret = SecretKey.generate().toBytes(), stored = direct.secret, source = ScreenWatch.shared.source
        if isDirect {
            (direct.isLocal, direct.secret) = (ProcessInfo.processInfo.environment["AURAFALL_RELAY"] != "1", { secret })
            ScreenWatch.shared.source = {
                let screen = PretendScreen()
                Task { for i in 1..<400 { try? await Task.sleep(for: .milliseconds(100)); screen.draw(i) } }
                return screen
            }
            await direct.start()
            #expect(await AppControl.waitUntil(30) { direct.state == .ready })   // a relay has to know this Mac first
        }
        defer { ScreenWatch.shared.source = source; (direct.isLocal, direct.secret) = (false, stored); if isDirect { Task { await direct.stop() } } }
        link.phones.newCode(now: Date().addingTimeInterval(600))   // Gradle may take longer than a code lasts
        let p = app(isDirect ? link.pairingLink ?? "" : "http://127.0.0.1:\(port)", link.phones.code!.text), input = Pipe(), output = Pipe()
        (p.standardInput, p.standardOutput) = (input, output)
        var printed = ""
        Agent.follow(output) { data in
            printed += String(decoding: data, as: UTF8.self)
            while let end = printed.firstIndex(of: "\n") {
                let line = String(printed[..<end])
                printed.removeSubrange(...end)
                guard line.hasPrefix("mac: ") else { print("PHONE", line); continue }
                Task { input.fileHandleForWriting.write(Data(((try? await act(String(line.dropFirst(5)))) ?? "failed").utf8) + [0x0A]) }
            }
        }
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        #expect(await AppControl.waitUntil(400) { !p.isRunning })
        #expect(!p.isRunning && p.terminationStatus == 0)
    }
}
