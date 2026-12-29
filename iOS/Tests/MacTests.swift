import Foundation
@testable import Jarvis
import Testing

struct MacTests {
    @Test func triesAgainWithTheSameIDUntilTheMacAnswers() async throws {
        let server = try await Server { $1 < 3 ? .hangUp : .reply(200, #"{"status":"accepted","heard":"open chrome"}"#) }
        let mac = Mac(server.address, token: "secret"), request = Request(typed: "open chrome")
        let answer = try await untilAnswered(within: 120, pause: { _ in }) { try await mac.say(request, within: $0) }
        #expect(answer == Answer(status: "accepted", heard: "open chrome"))
        #expect(server.requests.map { $0.headers["x-request-id"] } == Array(repeating: request.id, count: 3))
        let headers = try #require(server.requests.last?.headers)
        #expect(headers["authorization"] == "Bearer secret")
        #expect(headers["x-aurafall"] == "1")
        #expect(headers["origin"] == nil)
    }

    @Test func saysWhichLanguageItIsInAndTheSameAgainWhenTriedAgain() async throws {
        let server = try await Server { $1 < 3 ? .hangUp : .reply(200, #"{"status":"accepted"}"#) }
        let mac = Mac(server.address)
        for request in [Request(typed: "打开浏览器", lang: .zh), Request(spoken: Array(repeating: 0, count: 160), lang: .zh), Request(typed: "open chrome")] {
            _ = try await untilAnswered(within: 120, pause: { _ in }) { try await mac.say(request, within: $0) }
        }
        #expect(server.requests.map { $0.headers["x-language"] } == ["zh", "zh", "zh", "zh", "en"])
        #expect(server.requests.map { $0.headers["content-type"] } == ["application/json", "application/json", "application/json", "audio/wav", "application/json"])
    }

    /// So that what the Mac heard too is done once. It counts from the end of the talking, so each try says it anew.
    @Test func saysHowLongAgoSomethingWasSaid() async throws {
        let server = try await Server { $1 < 3 ? .hangUp : .reply(200, #"{"status":"accepted"}"#) }
        let mac = Mac(server.address)
        for request in [Request(spoken: Array(repeating: 0, count: 160)), Request(typed: "open chrome")] {
            _ = try await untilAnswered(within: 120, pause: { _ in try? await Task.sleep(for: .milliseconds(30)) }) { try await mac.say(request, within: $0) }
        }
        let ago = server.requests.map { $0.headers["x-spoken-ago"].flatMap(Int.init) }
        #expect(ago.count == 4 && ago.last == .some(nil))
        let times = ago.compactMap(\.self)
        #expect(times.count == 3 && times[1] >= times[0] + 30 && times[2] >= times[1] + 30 && times[2] < 60_000)
        #expect(Request(spoken: []).spokenAgo(at: .now + 3_600) == 600_000)   // the most the Mac takes
    }

    @Test func givesUpAfterTwoMinutes() async throws {
        var now = 0.0, tries = 0
        let answer: Void? = try await untilAnswered(within: 120, now: { now }, pause: { now += $0 }) { left in
            #expect(left > 0 && left <= 120)
            tries += 1
            now += 1
            throw URLError(.notConnectedToInternet)
        }
        #expect(answer == nil)
        #expect(abs(now - 120) <= 1)
        #expect(10 ... 30 ~= tries)
    }

    @Test func isOnlySentWhileTheMacStillKnowsWhetherItHasDoneIt() {
        let request = Request(typed: "send it"), now = Date.now
        #expect(request.timeLeft(at: now) == 120)
        #expect(60 ... 71 ~= request.timeLeft(at: now + 500))
        #expect(request.timeLeft(at: now + 580) == 0)
    }

    @Test func aRefusalIsNotTriedAgainButABadGatewayIsNoAnswer() async throws {
        let server = try await Server { request, _ in request.path == "/v1/stop" ? .reply(502, "Bad Gateway") : .reply(409, #"{"error":"That is no longer waiting."}"#) }
        let mac = Mac(server.address)
        await #expect(throws: Refused(status: 409, message: "That is no longer waiting.")) { try await untilAnswered(within: 5, pause: { _ in }) { try await mac.confirm("c", true, within: $0) } }
        #expect(server.requests.count == 1)
        await #expect(throws: NotReady()) { try await mac.stop(within: 1) }
    }

    @Test func passesOnWhyTheMacIsNotReadyYet() async throws {
        let server = try await Server { _, _ in .reply(503, #"{"error":"Your Mac is still getting ready."}"#) }
        await #expect(throws: NotReady(why: "Your Mac is still getting ready.")) { try await Mac(server.address).stop(within: 1) }
    }

    @Test func neverTakesTheTokenElsewhere() async throws {
        let other = try await Server { _, _ in .reply(200, #"{"status":"accepted"}"#) }
        let there = other.address
        let server = try await Server { _, _ in .reply(307, headers: ["Location": there + "/v1/stop"]) }
        await #expect(throws: NotReady()) { try await Mac(server.address, token: "secret").stop(within: 2) }
        #expect(other.requests.isEmpty)
    }

    @Test func followsTheEventsAndIgnoresComments() async throws {
        let server = try await Server { _, _ in
            .raw("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n: hello\n\nevent: state\ndata: {\"seq\":1,\"phase\":\"idle\"}\n\n: still here\n\nevent: state\ndata: {\"seq\":2,\"phase\":\"thinking\"}\n\n")
        }
        var signs = 0, seen: [MacState] = []
        try await Mac(server.address).events { signs += 1 } show: { seen.append($0) }
        #expect(seen == [MacState(seq: 1), MacState(seq: 2, phase: .thinking)])
        #expect(signs >= 6)
    }

    @Test(.timeLimit(.minutes(1))) func stopsWaitingAtOnceWhenCancelledOrTheNetworkIsGone() async throws {
        let server = try await Server { _, _ in .silence }
        let mac = Mac(server.address), start = uptime()
        let events = Task { try await mac.events {} show: { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        events.cancel()
        await #expect(throws: CancellationError.self) { try await events.value }
        let stop = Task { try await mac.stop(within: 30) }
        try await Task.sleep(for: .milliseconds(300))
        mac.hangUp()
        await #expect(throws: (any Error).self) { try await stop.value }
        #expect(uptime() - start < 5)
    }

    @Test func asksForTheNextPictureWithTheTagOfTheLastOverOneConnection() async throws {
        let server = try await Server { _, number in
            switch number {
            case 1, 3: .reply(200, "png", headers: ["ETag": "t\(number)"])
            case 2: .reply(204)
            case 4: .reply(409, #"{"error":"Somebody at your Mac ended this."}"#)
            default: .reply(503, #"{"error":"Your Mac is locked"}"#)
            }
        }
        let mac = Mac(server.address)
        let first = try #require(await mac.watch("view", after: nil))
        #expect(first.tag == "t1")
        #expect(first.file == Data("png".utf8))
        #expect(try await mac.watch("view", after: first.tag) == nil)
        #expect(try await mac.watch("view", after: first.tag)?.tag == "t3")
        await #expect(throws: Refused(status: 409, message: "Somebody at your Mac ended this.")) { try await mac.watch("view", after: "t3") }
        await #expect(throws: NotReady(why: "Your Mac is locked")) { try await mac.watch("view", after: "t3") }
        #expect(server.requests.map { $0.headers["if-none-match"] } == [nil, "t1", "t1", "t3", "t3"])
        #expect(server.requests.allSatisfy { $0.headers["x-live"] == "view" })
        #expect(Set(server.requests.prefix(4).map(\.connection)).count == 1)
    }
}
