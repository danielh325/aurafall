import Foundation
import Testing
@testable import Aurafall

extension SharedAgentTests {
    /// The real web app in a real (headless) browser with a fed microphone, against the real server, Parakeet and Kokoro; only Claude and the Mac's apps are pretend.
    /// Needs Bun, which gets Playwright by itself, and once: bunx playwright@1.65.2 install --only-shell chromium
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2ePhoneApp   (AURAFALL_SHOTS=folder keeps pictures of the app)
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2ePhoneApp() async throws {
        let bun = try #require(["\(NSHomeDirectory())/.bun/bin/bun", "/opt/homebrew/bin/bun", "/usr/local/bin/bun"].first(where: FileManager.default.isExecutableFile), "Install Bun first: https://bun.sh")
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, mac = PretendMac(), port = link.server.port
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil; scene.end() }
        #expect(await Parakeet.shared.load())
        await NaturalVoice.shared.load()
        #expect(NaturalVoice.shared.state == .ready)
        (link.hear, link.voice) = ({ await Parakeet.shared.transcribe($0) }, PhoneLink.kokoro)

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
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: bun)
        p.arguments = ["run", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/test-phone.mjs").standardizedFileURL.path, "http://127.0.0.1:\(port)"]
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
        #expect(await AppControl.waitUntil(240) { !p.isRunning })
        #expect(!p.isRunning && p.terminationStatus == 0)
    }
}
