import Foundation
import Synchronization
import Testing
@testable import Jarvis

@MainActor struct ControlsTests {
    private nonisolated static func page(_ seq: Int, sounds: Bool = true) -> String {
        #"{"seq":\#(seq),"tag":"t\#(seq)","forms":{"task":\#(task),"later":{"title":"L","save":"S","fields":[{"key":"a","type":"hologram","title":"A"}]}},"pages":[{"id":"voice","title":"Voice","detail":"x","sections":[{"title":"A","rows":["#
            + #"{"type":"slider","key":"speechSpeed","title":"Speed","value":1.0,"min":0.5,"max":2,"step":0.1,"unit":"×"},"#
            + #"{"type":"toggle","key":"listeningSounds","title":"Sounds","value":\#(sounds)},"#
            + #"{"type":"toggle","key":"listenForName","title":"Name","value":false,"owner":"on"},"#
            + #"{"type":"choice","key":"awakeMinutes","title":"Awake","value":60,"owner":"always","options":[{"value":60,"title":"1 hour"},{"value":0,"title":"No limit"}]},"#
            + #"{"type":"hologram","title":"Later","value":[1]},"#
            + #"{"type":"item","title":"27 · Tests","actions":[{"do":"awake.stop","title":"Stop","ask":"Sure?","danger":true},"#
            + #"{"do":"task.save","title":"New task","on":"7","form":"task","values":{"kind":"now"},"was":"w1"},{"do":"x","title":"X","form":"later"}]}]}]}]}"#
    }

    private nonisolated static let task = #"{"title":"New task","save":"Start","fields":[{"key":"text","type":"lines","title":"Do this"},"#
        + #"{"key":"kind","type":"choice","title":"When","options":[{"value":"now","title":"Now"},{"value":"later","title":"Later"}]},"#
        + #"{"key":"at","type":"moment","title":"At","when":{"kind":["later"]}},"#
        + #"{"key":"days","type":"number","title":"Days","when":{"kind":["later","daily"],"repeats":[true]}}]}"#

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

    @Test func aFormAsksOnlyForWhatBelongsTogether() throws {
        let settings = try JSONDecoder().decode(MacSettings.self, from: Data(Self.page(1).utf8))
        #expect(Array(settings.forms.keys) == ["task"])   // only a newer app can show the other one
        let fields = try #require(settings.forms["task"]).fields
        func shown(_ values: [String: ControlValue]) -> [String] { fields.filter { $0.isShown(values) }.map(\.key) }
        #expect(shown([:]) == ["text", "kind"])
        #expect(shown(["kind": .text("later")]) == ["text", "kind", "at"])
        #expect(shown(["kind": .text("later"), "repeats": .flag(true)]) == ["text", "kind", "at", "days"])
        #expect(shown(["kind": .text("now"), "repeats": .flag(true)]) == ["text", "kind"])
    }

    @Test func aFormStaysOpenUntilTheMacHasTakenIt() async throws {
        let server = try await Self.server([#"{"status":"refused","message":"Say what to do."}"#, #"{"status":"ask","message":"Really?"}"#, #"{"status":"ok","message":"Saved."}"#])
        try await with(server) { controls, rows in
            let actions = try #require(rows[4].actions)
            controls.act(actions[2])
            #expect(controls.draft == nil && !controls.isBusy)   // its form is one the app doesn't know
            controls.act(actions[1])
            #expect(controls.draft?.isChanged == false && !controls.isBusy)
            controls.save()
            try await until { !controls.isBusy }
            #expect(controls.draft?.problem == "Say what to do." && controls.message == nil)
            controls.fill("text", with: .text("Open Mail"))
            #expect(controls.draft?.problem == nil && controls.draft?.isChanged == true)
            controls.save()
            try await until { controls.question != nil && !controls.isBusy }
            #expect(controls.draft != nil)
            controls.answer(true)
            try await until { !controls.isBusy }
            #expect(controls.draft == nil && controls.message == "Saved.")

            let sent = try #require(Self.changes(server).last.flatMap { try JSONSerialization.jsonObject(with: Data($0.body)) as? [String: Any] })
            let values = try #require(sent["values"] as? [String: Any])
            #expect(sent["do"] as? String == "task.save" && sent["on"] as? String == "7" && sent["was"] as? String == "w1" && sent["sure"] as? Bool == true)
            #expect(Set(values.keys) == ["text", "kind", "at"] && values["text"] as? String == "Open Mail" && values["kind"] as? String == "now")
            #expect((values["at"] as? Double ?? 0) > Date.now.timeIntervalSince1970)   // what its picker shows, even if nobody touched it
        }
    }

    @Test func aClosedFormStillTellsWhatBecameOfIt() async throws {
        let server = try await Self.server([#"{"status":"refused","message":"Too late."}"#])
        try await with(server) { controls, rows in
            controls.act(try #require(rows[4].actions?[1]))
            controls.save()
            controls.close()
            try await until { !controls.isBusy }
            #expect(controls.draft == nil && controls.message == "Too late.")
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

    @Test(.timeLimit(.minutes(1))) func saysIfTheMacIsTooOld() async throws {
        let server = try await Server { _, _ in .reply(404, #"{"error":"Not found."}"#) }
        let controls = Controls(Mac(server.address, token: "secret"), language: "en", owner: { nil })
        await controls.follow()
        #expect(controls.isTooOld && !controls.canChange)
    }
}
