import Foundation
import Testing
@testable import Aurafall

@Test func aScrollIsMarkedOnceAndOnlyForWhatFollowsIt() {
    let marks = ScrollMarks(), now = ContinuousClock.now
    #expect(marks.shown(by: now) == nil)
    marks.add(7, at: now)
    #expect(marks.shown(by: nil) == nil && marks.shown(by: now - .milliseconds(5)) == nil)
    #expect(marks.shown(by: now + .milliseconds(60)) == 7 && marks.shown(by: now + .milliseconds(90)) == nil)
    // Quick taps: the newest that can be seen stands for those before it.
    marks.add(8, at: now); marks.add(9, at: now + .milliseconds(20)); marks.add(10, at: now + .milliseconds(200))
    #expect(marks.shown(by: now + .milliseconds(80)) == 9 && marks.shown(by: now + .milliseconds(250)) == 10)
    // At the end of a page nothing moves, and what changes later has another reason.
    marks.add(11, at: now)
    #expect(marks.shown(by: now + .seconds(3)) == nil && marks.shown(by: now + .seconds(3)) == nil)
}

@Test func aWatchedScrollGoesToTheMainPartOfTheWindow() {
    typealias Area = ScrollPlace.Area
    let window = CGRect(x: 0, y: 0, width: 1000, height: 800), list = Area(frame: CGRect(x: 0, y: 50, width: 250, height: 750), scrolls: true), page = Area(frame: CGRect(x: 250, y: 50, width: 750, height: 750), scrolls: true)
    let still = Area(frame: window, scrolls: false), middle = CGPoint(x: 625, y: 425)
    func target(_ areas: [Area], _ x: Double, _ y: Double) -> CGPoint { ScrollPlace.target(in: window, areas: areas, pointer: CGPoint(x: x, y: y)) }
    #expect(target([list, page], 100, 400) == middle)                        // it was on the list at the side
    #expect(target([list, page], 900, 700) == CGPoint(x: 900, y: 700))       // already where it belongs
    #expect(target([still, list, page], 100, 400) == middle)                 // what has nothing to scroll doesn't count, however large
    #expect(target([page, Area(frame: CGRect(x: 300, y: 100, width: 200, height: 200), scrolls: true)], 350, 150) == middle)   // a small list within the page
    #expect(target([Area(frame: CGRect(x: 250, y: 50, width: 750, height: 5000), scrolls: true)], 5, 5) == middle)             // only the part that can be seen
    #expect(target([Area(frame: CGRect(x: 0, y: 0, width: 90, height: 90), scrolls: true), still], 5, 5) == CGPoint(x: 500, y: 400))   // a tiny list isn't the main part
}

@Test func withoutKnownPartsItGoesToTheMiddleOfTheWindow() {
    let window = CGRect(x: 100, y: 50, width: 1000, height: 800), middle = CGPoint(x: 600, y: 450)
    for (pointer, target) in [(CGPoint(x: 5, y: 5), middle), (CGPoint(x: 150, y: 400), middle), (CGPoint(x: 600, y: 60), middle), (CGPoint(x: 700, y: 300), CGPoint(x: 700, y: 300))] {
        #expect(ScrollPlace.target(in: window, areas: [], pointer: pointer) == target)
    }
}

extension SharedAgentTests {
    @MainActor @Test func aPhoneScrollsWhatItWatches() async throws {
        let scene = try await PhoneScene(), watch = ScreenWatch.shared, take = watch.take, times = (watch.every, watch.patience), link = scene.link, scroll = link.scrollScreen
        defer { watch.end(); watch.take = take; (watch.every, watch.patience) = times; link.scrollScreen = scroll; scene.end() }
        (watch.every, watch.patience) = (5, 10)   // far apart, so that only a scroll can bring the next one soon
        var page = 0, drawn = 0, moves: [Int] = [], problem: Error?
        watch.take = { Data("page \(drawn)".utf8) }
        link.scrollScreen = { by in
            if let problem { throw problem }
            moves.append(by)
            page += 1
            Task { try? await Task.sleep(for: .milliseconds(60)); drawn = page }   // an app takes a moment to draw
        }
        let phone = try scene.pair("Redmi"), view = UUID().uuidString, asked = scene.requests.count
        func tap(_ id: Int, _ by: Any = 600, view: String? = view, token: String? = phone.token) async throws -> Answer {
            try await scene.ask("POST", "/v1/scroll", token, view.map { ["X-Live": $0] } ?? [:], try JSONSerialization.data(withJSONObject: ["id": id, "by": by]))
        }
        func look(after tag: String? = nil) async throws -> Answer { try await scene.ask("GET", "/v1/screen", phone.token, ["X-Live": view].merging(tag.map { ["If-None-Match": $0] } ?? [:]) { $1 }) }
        func header(_ name: String, _ answer: Answer) -> String? { answer.head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 2)) } }

        let first = try await look(), tag = try #require(header("etag", first))
        #expect(header("x-scroll", first) == nil)
        async let next = look(after: tag)
        try await Task.sleep(for: .milliseconds(200))
        let began = Date()
        let answer = try await tap(1)
        #expect(answer.status == 200 && answer.json["way"] as? String == "tailscale")
        let new = try await next
        #expect(new.body == Data("page 1".utf8) && header("x-scroll", new) == "1" && Date().timeIntervalSince(began) < 1, "\(Date().timeIntervalSince(began))")
        // The kept picture is from before, so whoever asks only now doesn't get it.
        _ = try await tap(2, -600)
        try await Task.sleep(for: .milliseconds(100))
        let late = try await look(after: header("etag", new))
        #expect(late.body == Data("page 2".utf8) && header("x-scroll", late) == "2" && moves == [600, -600])
        #expect(scene.requests.count == asked && scene.session.phase == .idle)   // nothing of it is a request

        // Never while something is worked on, asked or locked, and not for just anybody.
        for phase in [Phase.thinking, .acting("Clicking"), .confirming("Send this")] {
            scene.session.phase = phase
            #expect(try await tap(3).status == 409)
        }
        scene.session.phase = .idle
        Voice.isScreenLocked = { true }
        #expect(try await tap(3).status == 503)
        Voice.isScreenLocked = { false }
        #expect(try await tap(3, token: nil).status == 401)
        for wrong in [try await tap(-1), try await tap(3, 0), try await tap(3, 50_000), try await tap(3, "far"), try await tap(3, view: nil), try await tap(3, view: "x")] { #expect(wrong.status == 400) }
        problem = ToolError.failed("No window to scroll")
        #expect(try await tap(3).json["error"] as? String == "There is no window to scroll on your Mac.")
        problem = ToolError.permission("no")
        #expect(try await tap(3).status == 503)
        problem = nil
        // Stop at the Mac ends this too.
        _ = try await look()
        watch.end()
        #expect(try await tap(3).status == 409 && moves.count == 2)
    }
}
