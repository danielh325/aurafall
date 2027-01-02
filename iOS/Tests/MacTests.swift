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
        let times = server.requests.compactMap { $0.headers["x-spoken-ago"].flatMap(Int.init) }
        #expect(times.count == 4 && times[1] >= times[0] + 30 && times[2] >= times[1] + 30 && times[2] < 60_000)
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

extension MacTests {
    /// Or the Mac would say something too.
    @Test func tellsTheMacThatTheIPhoneAnswers() async throws {
        let server = try await Server { _, _ in .reply(200, #"{"status":"yes"}"#) }
        #expect(try await !Mac(server.address).called())
        #expect(server.requests.map(\.path) == ["/v1/called"])
        #expect(server.requests.first?.headers["x-answers"] == "1")
    }

    @Test func streamedAudioFallsBackWithoutChangingIdentityOrApprovalContext() async throws {
        let server = try await Server { request, number in
            if request.path == "/v1/audio" { return .reply(200) }
            if number == 2 { return .reply(409, #"{"error":"Send the complete recording."}"#) }
            return .reply(200, #"{"status":"locked"}"#)
        }
        let mac = Mac(server.address)
        var request = Request(spoken: [1, 2, 3, 4], lang: .auto)
        request.handsFree = true
        request.locked = true
        request.uploaded = 4
        try await mac.audio(Data([1,0,2,0]), id: request.id, lang: .auto, offset: 0, preview: true)
        #expect(try await mac.say(request, within: 10).status == "locked")
        let sent = server.requests
        #expect(sent.map(\.path) == ["/v1/audio", "/v1/say", "/v1/say"])
        #expect(sent.allSatisfy { $0.headers["x-request-id"] == request.id && $0.headers["x-language"] == "auto" })
        #expect(sent.first?.headers["x-preview"] == "1")
        #expect(sent.map { $0.headers["x-offset"] } == ["0", "4", nil])
        #expect(sent.map { $0.headers["content-length"] } == ["4", "4", "52"])
        #expect(sent.dropFirst().allSatisfy { $0.headers["x-locked"] == "1" && $0.headers["x-by-itself"] == "1" })
        #expect(sent.dropFirst().allSatisfy { $0.headers["x-knows"] == "aside" && $0.headers["x-called"] == nil })
    }

    @Test func onlyAsksForACountdownIfSomeoneCanSeeIt() async throws {
        let server = try await Server { _, _ in .reply(200, #"{"status":"accepted"}"#) }
        var request = Request(spoken: [1, 2])
        _ = try await Mac(server.address).say(request, within: 10)
        request.seesCountdown = true
        _ = try await Mac(server.address).say(request, within: 10)
        _ = try await Mac(server.address).say(Request(typed: "hi"), within: 10)
        #expect(server.requests.map { $0.headers["x-knows"] } == ["aside", "aside, countdown", "aside"])
        #expect(server.requests.map { $0.headers["x-called"] } == ["1", "1", nil])
    }

    @Test func playsSpeechPartsAndReturnsUnreadText() async throws {
        let server = try await Server { _, _ in .reply(200, "\u{3}\0\0\0\u{3}Hi.\u{1}\0\0\0\u{2}ab\u{3}\0\0\0\u{4}Bye.\u{1}\0\0\0\u{2}cd\0\0\0\0\u{4}rest") }
        var heard: [String] = []
        let rest = try await Mac(server.address).speechParts("id", from: 2, says: { heard.append($0) }) { heard.append(String(decoding: $0, as: UTF8.self)) }
        #expect(rest == "rest" && heard == ["Hi.", "ab", "Bye.", "cd"])
        #expect(server.requests.first?.headers["x-from"] == "2" && server.requests.first?.headers["x-says"] == "1")
    }

    @Test func unlockRequestsSendOnlyTheKeyAndProofOnce() async throws {
        let server = try await Server { _, n in
            n == 1 ? .reply(200, #"{"challenge":"AQID"}"#) : .reply(403, #"{"error":"Expired"}"#)
        }
        let mac = Mac(server.address, token: "secret")
        let challenge = try await mac.faceUnlock("key", Data([4, 5, 6]))
        #expect(challenge.challenge == Data([1, 2, 3]))
        let error = await #expect(throws: Refused.self) { try await mac.faceUnlock("signature", Data([7, 8, 9])) }
        #expect(error?.status == 403)
        #expect(server.requests.count == 2)
        for (request, expected) in zip(server.requests, [["key": "BAUG"], ["signature": "BwgJ"]]) {
            #expect(request.path == "/v1/unlock" && request.headers["authorization"] == "Bearer secret")
            #expect(try JSONDecoder().decode([String: String].self, from: Data(request.body)) == expected)
        }
    }

    @Test func scrollsOnlyOnceEvenIfTheMacRefuses() async throws {
        let server = try await Server { _, _ in .reply(409, #"{"error":"There is no window to scroll."}"#) }
        let error = await #expect(throws: Refused.self) { try await Mac(server.address, token: "secret").scroll("view", by: -250) }
        #expect(error?.status == 409 && error?.message == "There is no window to scroll.")
        let request = try #require(server.requests.first), sent = try #require(JSONSerialization.jsonObject(with: Data(request.body)) as? [String: Int])
        #expect(server.requests.count == 1 && request.path == "/v1/scroll" && request.headers["x-live"] == "view")
        #expect(sent["by"] == -250 && (1 ... Int(UInt32.max)).contains(sent["id"] ?? 0))
    }

    @Test func coordinatesGreetingsAndAcknowledgesAlerts() async throws {
        let server = try await Server { _, _ in .reply(200, #"{"status":"mac"}"#) }
        let mac = Mac(server.address)
        #expect(try await mac.called())
        try await mac.acknowledge(UUID())
        #expect(server.requests.map(\.path) == ["/v1/called", "/v1/agent-alert/ack"])
    }

    @Test(.timeLimit(.minutes(1))) func looksForNewsAndLetsGoAgain() async throws {
        let server = try await Server { _, _ in
            .raw("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\nevent: state\ndata: {\"seq\":1,\"phase\":\"idle\",\"agentAlerts\":[{\"id\":\"0F0E0D0C-0B0A-4908-8706-050403020100\",\"text\":\"The tests pass.\",\"lang\":\"en\"}]}\n\n")
        }
        #expect(await Mac(server.address).news().map(\.text) == ["The tests pass."])
        let gone = try await Server { _, _ in .hangUp }, silent = try await Server { _, _ in .silence }
        #expect(await Mac(gone.address).news().isEmpty)
        let look = Task { await Mac(silent.address).news() }
        while silent.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        look.cancel()
        #expect(await look.value.isEmpty)
    }

    @Test func onlyAGreetingAtTheStartWakesJarvis() {
        #expect(Greeting("Hi Jarvis") == .hello)
        #expect(Greeting("Hey Jarvis, open Mail") == .continuation)
        #expect(Greeting("Bye Jarvis") == .bye)
        #expect(Greeting("tell him hi Jarvis") == .other)
        #expect(Greeting("buy Jarvis a gift") == .other)
    }
}

#if os(macOS)
import IrohLib

extension MacTests {
    @Test(.timeLimit(.minutes(1))) func directStreamUsesTheTicketAndReadsSplitReplies() async throws {
        let alpn = Data("aurafall-phone/1".utf8)
        let server = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), alpns: [alpn], relayMode: .disabled()))
        defer { Task { try? await server.close() } }
        let ticket = try EndpointTicket.fromAddr(addr: server.addr()).description
        let key = Direct.newKey()
        let route = Direct(ticket: ticket, key: key, local: true)
        defer { route.close() }
        let client = Task {
            try await route.send(URLRequest(url: URL(string: "https://direct.invalid/v1/state")!))
        }
        let incoming = try #require(await server.acceptNext())
        let connection = try await incoming.accept().connect()
        let stream = try await connection.acceptBi()
        let request = try await stream.recv().read(sizeLimit: 4096)
        #expect(request.starts(with: "GET /v1/state HTTP/1.1".utf8))
        try await stream.send().writeAll(buf: Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nETag: a\r\n".utf8))
        try await stream.send().writeAll(buf: Data("\r\nhello".utf8))
        try await stream.send().finish()
        let reply = try await client.value
        #expect(reply.tag == "a" && reply.file == Data("hello".utf8))
    }
}
#endif
