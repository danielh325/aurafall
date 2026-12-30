import Foundation
import Synchronization
import Testing
@testable import Jarvis

@MainActor struct ControlsTests {
    private nonisolated static func page(_ seq: Int, sounds: Bool = true) -> String {
        #"{"seq":\#(seq),"tag":"t\#(seq)","forms":{},"pages":[{"id":"voice","title":"Voice","detail":"x","sections":[{"title":"A","rows":["#
            + #"{"type":"slider","key":"speechSpeed","title":"Speed","value":1.0,"min":0.5,"max":2,"step":0.1,"unit":"×"},"#
            + #"{"type":"toggle","key":"listeningSounds","title":"Sounds","value":\#(sounds)},"#
            + #"{"type":"toggle","key":"listenForName","title":"Name","value":false,"owner":"on"},"#
            + #"{"type":"choice","key":"awakeMinutes","title":"Awake","value":60,"owner":"always","options":[{"value":60,"title":"1 hour"},{"value":0,"title":"No limit"}]},"#
            + #"{"type":"hologram","title":"Later","value":[1]},"#
            + #"{"type":"item","title":"27 · Tests","actions":[{"do":"awake.stop","title":"Stop","ask":"Sure?","danger":true}]}]}]}]}"#
    }

    /// Answers each change with the next of `answers`, and with the last one from then on.
    private static func server(_ answers: [String] = []) async throws -> Server {
        let count = Mutex(0)
        return try await Server { request, _ in
            if request.path == "/v1/settings/change" { return .reply(200, answers[min(count.withLock { $0 += 1; return $0 }, answers.count) - 1]) }
            if request.headers["if-none-match"] != nil { Thread.sleep(forTimeInterval: 0.05); return .reply(204, "") }
            return .reply(200, page(1))
        }
    }

    private static func changes(_ server: Server) -> [Server.Request] { server.requests.filter { $0.path == "/v1/settings/change" } }

    private func until(_ isTrue: () -> Bool) async throws {
        for _ in 0 ..< 1_000 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue())
    }

    /// Follows the Mac while `body` runs.
    private func with(_ server: Server, owner: @escaping () async -> String? = { nil }, _ body: (Controls, [ControlRow]) async throws -> Void) async throws {
        let controls = Controls(Mac(server.address, token: "secret"), pace: .init(answer: 2, retry: 0.02), language: "en", owner: owner)
        let following = Task { await controls.follow() }
        defer { following.cancel() }
        try await until { controls.settings != nil }
        try await body(controls, controls.settings?.pages.first?.sections.first?.rows ?? [])
    }

    @Test func readsThePagesAndLeavesOutWhatItDoesNotKnow() async throws {
        try await with(Self.server()) { _, rows in
            #expect(rows.map(\.type) == [.slider, .toggle, .toggle, .choice, .item])
            #expect(rows[1].value == .flag(true) && rows[3].value == .number(60) && rows[4].actions?.first?.what == "awake.stop")
            #expect(rows[0].snapped(1.23) == 1.2 && rows[0].snapped(9) == 2 && rows[0].snapped(0) == 0.5)
            #expect(rows[0].shown(1.2) == "1.2×" && rows[0].shown(1) == "1×")
        }
    }

    @Test func showsAChangeAtOnceAndKeepsItOnlyIfTheMacMadeIt() async throws {
        let server = try await Self.server([#"{"status":"refused","message":"No."}"#, #"{"status":"ok","page":\#(Self.page(5, sounds: false))}"#])
        try await with(server) { controls, rows in
            controls.set(rows[1], to: .flag(false))
            #expect(controls.value(of: rows[1]) == .flag(false) && !controls.canChange)
            try await until { !controls.isBusy }
            #expect(controls.value(of: rows[1]) == .flag(true) && controls.message == "No.")
            controls.set(rows[1], to: .flag(false))
            try await until { !controls.isBusy }
            #expect(controls.settings?.seq == 5 && controls.settings?.pages[0].sections[0].rows[1].value == .flag(false) && controls.message == nil)
        }
    }

    @Test func onlyTheOwnerChangesWhatGuardsTheMac() async throws {
        let server = try await Self.server([#"{"status":"ok"}"#])
        var asked = 0, why: String? = "No passcode."
        try await with(server, owner: { asked += 1; return why }) { controls, rows in
            controls.set(rows[2], to: .flag(true))
            try await until { !controls.isBusy }
            #expect(asked == 1 && controls.message == "No passcode." && Self.changes(server).isEmpty)
            why = nil
            controls.set(rows[2], to: .flag(true))
            try await until { !controls.isBusy }
            controls.set(rows[3], to: .number(0))   // still the same minute
            try await until { !controls.isBusy }
            #expect(asked == 2 && Self.changes(server).count == 2)
            controls.leave()
            controls.set(rows[3], to: .number(0))
            try await until { !controls.isBusy }
            #expect(asked == 3)
        }
    }

    @Test func asksForTheOwnerIfTheMacInsists() async throws {
        let server = try await Self.server([#"{"status":"owner"}"#, #"{"status":"ok"}"#])
        var asked = 0
        try await with(server, owner: { asked += 1; return nil }) { controls, rows in
            controls.set(rows[1], to: .flag(false))
            try await until { !controls.isBusy }
            #expect(asked == 1 && controls.message == nil)
            #expect(Self.changes(server).map { String(decoding: $0.body, as: UTF8.self).contains(#""owner":true"#) } == [false, true])
        }
    }

    @Test func theMacMayAskBack() async throws {
        let server = try await Self.server([#"{"status":"ask","message":"Really?"}"#, #"{"status":"ok"}"#])
        try await with(server) { controls, rows in
            let stop = try #require(rows[4].actions?.first)
            controls.act(stop)
            try await until { controls.question != nil && !controls.isBusy }
            #expect(controls.question?.text == "Really?")
            controls.answer(true)
            try await until { !controls.isBusy }
            let bodies = Self.changes(server).map { String(decoding: $0.body, as: UTF8.self) }
            #expect(bodies.count == 2 && !bodies[0].contains("sure") && bodies[1].contains(#""sure":true"#) && bodies[1].contains("awake.stop"))
        }
    }

    @Test func aLostAnswerChangesNothingTwice() async throws {
        let tries = Mutex(0)
        let server = try await Server { request, _ in
            if request.path == "/v1/settings/change" { return tries.withLock { $0 += 1; return $0 } == 1 ? .reply(503, "") : .reply(200, #"{"status":"ok"}"#) }
            if request.headers["if-none-match"] != nil { Thread.sleep(forTimeInterval: 0.05); return .reply(204, "") }
            return .reply(200, Self.page(1))
        }
        try await with(server) { controls, rows in
            controls.set(rows[1], to: .flag(false))
            try await until { !controls.isBusy }
            let ids = Self.changes(server).compactMap { $0.headers["x-request-id"] }
            #expect(ids.count == 2 && Set(ids).count == 1 && controls.message == nil)
        }
    }

    @Test func saysIfTheMacIsTooOld() async throws {
        let server = try await Server { _, _ in .reply(404, "") }
        let controls = Controls(Mac(server.address, token: "secret"), language: "en", owner: { nil })
        await controls.follow()
        #expect(controls.isTooOld && !controls.canChange)
    }
}
