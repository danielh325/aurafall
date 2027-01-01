import Foundation
import Testing
@testable import Aurafall

extension SharedAgentTests {
    @MainActor @Test func aPhoneFollowsTheScreen() async throws {
        let scene = try await PhoneScene(), watch = ScreenWatch.shared, take = watch.take, times = (watch.every, watch.patience, watch.leavesAfter)
        defer { watch.end(); watch.take = take; (watch.every, watch.patience, watch.leavesAfter) = times; scene.end() }
        (watch.every, watch.patience, watch.leavesAfter) = (0.05, 0.4, 0.5)
        var screen = "one", taken = 0
        watch.take = { taken += 1; return Data(screen.utf8) }
        let phone = try scene.pair("Redmi"), other = try scene.pair("Other"), view = UUID().uuidString
        func look(_ token: String? = phone.token, _ view: String = view, after tag: String? = nil) async throws -> Answer {
            var headers = ["X-Live": view]
            headers["If-None-Match"] = tag
            return try await scene.ask("GET", "/v1/screen", token, headers)
        }
        func tag(_ answer: Answer) -> String? { answer.head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("etag:") }.map { String($0.dropFirst(6)) } }

        // The first picture comes at once, the next only when it differs.
        let first = try await look(), one = try #require(tag(first))
        #expect(first.status == 200 && first.body == Data("one".utf8) && first.head.contains("image/jpeg") && first.head.contains("no-store") && watch.watcher == "Redmi")
        let began = Date(), still = try await look(after: one)
        #expect(still.status == 204 && still.body.isEmpty && Date().timeIntervalSince(began) >= 0.35)
        Task { try? await Task.sleep(for: .milliseconds(150)); screen = "two" }
        let second = try await look(after: one)
        #expect(second.status == 200 && second.body == Data("two".utf8) && tag(second) != one)
        // Several phones at once share the pictures.
        (taken, screen) = (0, "three")
        async let a = look(), b = look(other.token, UUID().uuidString), c = look(other.token, UUID().uuidString)
        let all = try await [a, b, c]
        #expect(all.allSatisfy { $0.status == 200 } && taken <= 2, "\(taken)")

        // Nobody else gets it.
        #expect(try await look(nil).status == 401)
        #expect(try await look(phone.token, "x").status == 400)
        #expect(try await scene.ask("GET", "/v1/screen", phone.token, ["X-Live": view, "Tailscale-Funnel-Request": "?1"]).status == 403)

        // The sign goes when the phone has left, also in the middle of waiting.
        watch.patience = 10
        let leaver = try scene.client()
        leaver.send(scene.bytes("GET", "/v1/screen", phone.token, ["X-Live": view, "If-None-Match": try #require(tag(all[0]))]))
        #expect(await AppControl.waitUntil(2) { watch.watcher != nil })
        try await Task.sleep(for: .milliseconds(200))
        leaver.hangUp()
        #expect(await AppControl.waitUntil(3) { watch.watcher == nil })
        watch.patience = 0.4

        // Stop at the Mac ends this time of watching, not the next one.
        _ = try await look()
        watch.end()
        #expect(watch.watcher == nil)
        #expect(try await look().status == 409)
        let anew = UUID().uuidString
        #expect(try await look(phone.token, anew).status == 200)
        Task { try? await Task.sleep(for: .milliseconds(100)); watch.end() }
        #expect(try await look(phone.token, anew, after: tag(look(phone.token, anew))).status == 409)   // while the phone waits

        // What the phone is told when there is nothing to see.
        Voice.isScreenLocked = { true }
        #expect(try await look(phone.token, UUID().uuidString).status == 503)
        Voice.isScreenLocked = { false }
        watch.take = { throw ToolError.permission("no") }
        screen = "four"; try await Task.sleep(for: .milliseconds(100))
        #expect(try await look(phone.token, UUID().uuidString).json["error"] as? String == "Aurafall isn't allowed to see the screen yet. On your Mac, turn on Screen Recording for it in System Settings.")
        // A phone that is removed sees nothing more.
        watch.take = { Data(screen.utf8) }
        _ = try await look()
        scene.link.remove(phone.id)
        #expect(watch.watcher == nil)
        #expect(try await look().status == 401)
    }
}

extension SharedAgentTests {
    @MainActor @Test func latePhoneCaptureCannotReplaceNewView() async throws {
        let watch = ScreenWatch(), phone = UUID()
        defer { watch.end() }
        // Keep the fresh picture cached even if a busy runner takes more than 100 ms
        // to resume the old capture. The test below measures the actual refresh interval.
        watch.every = 10
        watch.activeEvery = 10
        var pending: CheckedContinuation<Data, Never>?
        var calls = 0
        watch.take = {
            calls += 1
            if calls == 1 { return await withCheckedContinuation { pending = $0 } }
            return Data("fresh".utf8)
        }
        let old = Task { try await watch.next(after: nil, view: "old", phone: phone, name: "Old") }
        try #require(await AppControl.waitUntil(2) { pending != nil })
        watch.end()
        let fresh = Task { try await watch.next(after: nil, view: "new", phone: phone, name: "New") }
        let restarted = await AppControl.waitUntil(2) { calls == 2 }
        pending?.resume(returning: Data("old".utf8))
        #expect(restarted)
        guard case .ended = try await old.value, case .picture(let first) = try await fresh.value,
              case .picture(let next) = try await watch.next(after: nil, view: "new", phone: phone, name: "New") else {
            Issue.record("Incorrect phone view after stop")
            return
        }
        #expect(first.jpeg == Data("fresh".utf8) && next.tag == first.tag && calls == 2)
        #expect(watch.watcher == "New")
    }
}

extension SharedAgentTests {
    @MainActor @Test func aChangedScreenReachesThePhonePromptly() async throws {
        let scene = try await PhoneScene(), watch = ScreenWatch.shared, saved = watch.take
        defer { watch.end(); watch.take = saved; scene.end() }
        let phone = try scene.pair("Phone"), view = UUID().uuidString
        var page = 0
        watch.take = { Data("page \(page)".utf8) }
        var headers = ["X-Live": view]
        var answer = try await scene.ask("GET", "/v1/screen", phone.token, headers)
        for delay in [0, 60, 120] {
            let line = try #require(answer.head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("etag:") })
            headers["If-None-Match"] = String(line.dropFirst(6))
            try await Task.sleep(for: .milliseconds(delay))
            page += 1
            let start = ContinuousClock.now
            answer = try await scene.ask("GET", "/v1/screen", phone.token, headers)
            let elapsed = ContinuousClock.now - start
            print("Screen update after \(delay) ms between requests took \(elapsed)")
            #expect(answer.body == Data("page \(page)".utf8))
            #expect(elapsed < .milliseconds(500))
        }
    }
}
