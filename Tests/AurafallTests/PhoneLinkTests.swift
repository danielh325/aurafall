import CoreImage
import Foundation
import Testing
@testable import Aurafall

@Test func onlyPlainRecordingsAreTaken() {
    let good = Wave.encode([0, 0.5, -0.5, 1], rate: 16_000)
    let samples = Wave.decode(good) ?? []
    #expect(samples.count == 4 && abs(samples[1] - 0.5) < 0.001 && abs(samples[2] + 0.5) < 0.001)
    func changed(_ at: Int, _ byte: UInt8) -> Data { var file = good; file[at] = byte; return file }
    #expect(Wave.decode(Wave.encode([0, 0.5], rate: 24_000)) == nil)
    #expect(Wave.decode(changed(20, 3)) == nil && Wave.decode(changed(22, 2)) == nil && Wave.decode(changed(34, 8)) == nil)   // float, stereo, 8-bit
    #expect(Wave.decode(changed(40, 200)) == nil && Wave.decode(changed(43, 255)) == nil)   // claims more sound than there is
    #expect(Wave.decode(changed(19, 255)) == nil && Wave.decode(changed(0, 0)) == nil && Wave.decode(changed(36, 0)) == nil)
    for length in 0..<good.count { #expect(Wave.decode(good.prefix(length)) == nil) }
    #expect(Wave.decode(Wave.encode([Float](repeating: 0, count: 61 * 16_000), rate: 16_000)) == nil)
    let extra = good.prefix(36) + Data("LIST".utf8) + Data([3, 0, 0, 0, 1, 2, 3, 0]) + good.dropFirst(36)   // what some recorders add, with an odd length
    #expect(Wave.decode(extra)?.count == 4)
}

@MainActor @Test func pairingCodesWorkOnceAndNotForLong() throws {
    let name = "phone-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let phones = PairedPhones(defaults: defaults), start = Date()
    func pair(_ code: String, after seconds: TimeInterval = 0) -> String? {
        if case .paired(let token, _) = phones.pair(code: code, name: "My\nphone\u{202E}", platform: "web", now: start + seconds) { token } else { nil }
    }
    #expect(pair("") == nil && phones.all.isEmpty)   // no code has been made
    phones.newCode(now: start)
    let code = try #require(phones.code?.text)
    #expect(code.count == 10 && code.allSatisfy { $0.isLetter || $0.isNumber })
    #expect(pair(code, after: 301) == nil)
    phones.newCode(now: start)
    #expect(pair(code) == nil)   // the one before
    let second = try #require(phones.code?.text), token = try #require(pair(second))
    #expect(pair(second) == nil)
    #expect(phones.all.map(\.name) == ["My phone"] && phones.phone(withToken: token) != nil && phones.phone(withToken: token + "0") == nil && phones.phone(withToken: "") == nil)
    // Only a hash is kept, and it is still there after a restart.
    let stored = String(decoding: try #require(defaults.data(forKey: "pairedPhones")), as: UTF8.self)
    #expect(!stored.contains(token))
    #expect(PairedPhones(defaults: defaults).phone(withToken: token)?.id == phones.all[0].id)

    phones.newCode(now: start)
    let third = try #require(phones.code?.text)
    for _ in 1...PairedPhones.maxTries { #expect(pair("aaaaaaaaaa") == nil) }
    #expect(phones.code == nil && phones.isBlocked && pair(third) == nil)
    phones.newCode(now: start)
    #expect(try pair(#require(phones.code?.text)) != nil && !phones.isBlocked)
}

/// Stands in for Tailscale's command line tool. What it prints is what the real one (1.106) does.
@MainActor final class PretendTailscale {
    var state = "Running", hasHTTPS = true, serving = "{}\n", asked: [[String]] = []
    static let ours = #"{"TCP":{"443":{"HTTPS":true}},"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:47615"}}}}}"#

    func run(_ arguments: [String]) -> Tailscale.Output? {
        asked.append(arguments)
        switch arguments.joined(separator: " ") {
        case "status --json":
            return .init(status: 0, out: #"{"BackendState":"\#(state)","Self":{"DNSName":"Mac.example.ts.net."},"CertDomains":\#(hasHTTPS ? #"["mac.example.ts.net"]"# : "null")}"#, err: "")
        case "serve status --json": return .init(status: 0, out: serving, err: "")
        case "serve --bg --https=443 http://127.0.0.1:47615":
            guard hasHTTPS else { return .init(status: nil, out: "\nServe is not enabled on your tailnet.\nTo enable, visit:\n\n         https://login.tailscale.com/f/serve?node=abc\n\n", err: "") }
            serving = Self.ours
            return .init(status: 0, out: "Available within your tailnet:\n\nhttps://mac.example.ts.net/\n", err: "")
        case "serve --https=443 off": serving = "{}"; return .init(status: 0, out: "", err: "")
        default: return .init(status: 1, out: "", err: "error: unknown")
        }
    }
    var changes: [[String]] { asked.filter { $0.first == "serve" && $0 != ["serve", "status", "--json"] } }
}

@MainActor @Test func tailscaleIsOnlyChangedWhereItIsOurs() async {
    let pretend = PretendTailscale(), tailscale = Tailscale()
    tailscale.run = { pretend.run($0) }
    for (state, expected) in [("NeedsLogin", Tailscale.State.signedOut), ("Stopped", .off), ("NeedsMachineAuth", .needsApproval), ("Starting", .checking)] {
        pretend.state = state
        #expect(await tailscale.connect() == expected)
    }
    #expect(pretend.changes.isEmpty)
    pretend.state = "Running"
    #expect(await tailscale.connect() == .ready && tailscale.host == "mac.example.ts.net" && pretend.changes.count == 1)
    #expect(await tailscale.connect() == .ready && pretend.changes.count == 1)   // nothing left to do
    await tailscale.disconnect()
    #expect(pretend.serving == "{}")

    // Somebody else's address stays as it is, on and off.
    let count = pretend.changes.count
    for other in [#"{"TCP":{"443":{"HTTPS":true}},"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#,
                  #"{"TCP":{"443":{"HTTPS":true}},"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:47615"},"/x":{"Text":"hi"}}}}}"#,
                  #"{"TCP":{"443":{"TCPForward":"127.0.0.1:22"}}}"#, #"{"Foreground":{"abc":{"TCP":{"443":{"HTTPS":true}}}}}"#, "something new"] {
        pretend.serving = other
        #expect(await tailscale.connect() == .taken, "\(other)")
        await tailscale.disconnect()
        #expect(pretend.serving == other)
    }
    #expect(pretend.changes.count == count)
    pretend.serving = #"{"TCP":{"8443":{"HTTPS":true}},"Web":{"mac.example.ts.net:8443":{"Handlers":{"/":{"Path":"/x"}}}}}"#   // another port is no reason
    #expect(await tailscale.connect() == .ready)

    // Without HTTPS it asks once, shows Tailscale's own page, and goes on by itself when that is done.
    (pretend.serving, pretend.hasHTTPS) = ("{}", false)
    let page = URL(string: "https://login.tailscale.com/f/serve?node=abc")!, before = pretend.changes.count
    #expect(await tailscale.connect() == .needsHTTPS(page))
    #expect(await tailscale.connect() == .needsHTTPS(page) && pretend.changes.count == before + 1)
    pretend.hasHTTPS = true
    #expect(await tailscale.connect() == .ready)
    #expect(Tailscale.page(in: "go to https://login.tailscale.com.evil.example/x or http://login.tailscale.com/y") == nil)
    tailscale.run = { _ in nil }
    #expect(await tailscale.connect() == .notInstalled)
}

@MainActor @Test func onlyAPlainYesIsAYes() {
    for yes in ["Yes.", "yes, please", "Go ahead!", "Yes, go ahead.", "Send it."] { #expect(PhoneLink.isYes(yes) && !PhoneLink.isNo(yes), "\(yes)") }
    for no in ["No.", "Don’t send it", "cancel that", "No thanks", "No, don't."] { #expect(PhoneLink.isNo(no) && !PhoneLink.isYes(no), "\(no)") }
    for other in ["Okay.", "Yeah.", "yes but change the title first", "yesterday", "Mm-hmm", "", "do it later"] { #expect(!PhoneLink.isYes(other), "\(other)") }
    #expect(PhoneLink.shortened("One. " + String(repeating: "x", count: 900)) == "One." && PhoneLink.shortened("Done") == "Done")
}

@Test func phoneCamerasCanReadTheCode() throws {
    let link = "https://a-mac-with-a-rather-long-name.example-tailnet.ts.net/#pair=abcdefghjk", code = CIImage(cgImage: try #require(QRCode.image(link)))
    let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: code.transformed(by: .init(scaleX: 8, y: 8))).first as? CIQRCodeFeature
    #expect(found?.messageString == link)
}

// MARK: Over real sockets

/// Sends exactly the bytes it is given, so it can misbehave as an attacker or a bad network would.
final class RawClient: @unchecked Sendable {
    private let fd = socket(AF_INET, SOCK_STREAM, 0)

    init(port: UInt16) throws {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let status = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard status == 0 else { throw POSIXError(.ECONNREFUSED) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    }
    deinit { hangUp() }

    private var isOpen = true
    func hangUp() { if isOpen { close(fd); isOpen = false } }

    @discardableResult func send(_ data: Data) -> Bool { data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) } == data.count }
    @discardableResult func send(_ text: String) -> Bool { send(Data(text.utf8)) }

    /// What arrives until `isEnough`, the other side hangs up (`ended`), or time runs out.
    func read(for seconds: Double = 5, until isEnough: @escaping @Sendable (Data) -> Bool = { _ in false }) async -> (data: Data, ended: Bool) {
        await withCheckedContinuation { c in
            DispatchQueue.global().async { [self] in
                var got = Data(), chunk = [UInt8](repeating: 0, count: 1 << 16)
                let deadline = Date() + seconds
                while !isEnough(got) {
                    var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let left = deadline.timeIntervalSinceNow
                    guard left > 0, poll(&waiting, 1, Int32(left * 1000) + 1) > 0 else { return c.resume(returning: (got, false)) }
                    let count = recv(fd, &chunk, chunk.count, 0)
                    guard count > 0 else { return c.resume(returning: (got, true)) }
                    got.append(contentsOf: chunk[..<count])
                }
                c.resume(returning: (got, false))
            }
        }
    }

    func answer(for seconds: Double = 5) async -> Answer { Answer(await read(for: seconds).data) }
}

struct Answer {
    var status = 0, head = "", body = Data()
    init(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return }
        head = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        body = Data(data[end.upperBound...])
        status = head.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
    }
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
}

/// A Mac with a silent Claude and phones that can talk to it over real sockets.
@MainActor final class PhoneScene {
    let link = PhoneLink.shared, session = Session.shared, agent = Agent.shared, settings = AppSettings.shared
    private let silentClaude: URL, claudePath: String, isScreenLocked = Voice.isScreenLocked, isUserGone = Away.isUserGone
    /// Everything that reached Claude or was done at once.
    var requests: [String] { session.transcript.filter { $0.hasPrefix("You: ") } }

    init(voice: Bool = false) async throws {
        silentClaude = try makeSilentClaude()
        claudePath = settings.claudePath
        (settings.claudePath, settings.speakReplies, Agent.sharesScreen) = (silentClaude.path, false, false)
        agent.interrupt()
        (session.phase, session.reply, session.transcript) = (.idle, nil, [])
        link.tailscale.run = { PretendTailscale().run($0) }
        Voice.isScreenLocked = { false }
        link.canHear = { true }
        link.hear = { _ in nil }
        link.words = { (try await $1($0), .off) }
        link.voice = { voice ? { $1([Float](repeating: 0.1, count: $0.count)) } : nil }
        _ = await link.tailscale.connect()   // so it knows the Mac's name
        try await link.open(port: 0)
    }

    func end() {
        link.close()
        link.phones.all.forEach { link.remove($0.id) }
        agent.interrupt(); Agent.clearHistory()
        (Voice.isScreenLocked, Away.isUserGone) = (isScreenLocked, isUserGone)
        (settings.claudePath, settings.speakReplies, session.phase, session.reply, link.server.deadlines, PhoneLink.confirmSeconds) = (claudePath, true, .idle, nil, .init(), 120)
        try? FileManager.default.removeItem(at: silentClaude)
    }

    func pair(_ name: String = "Phone", platform: String = "web") throws -> (id: UUID, token: String) {
        link.phones.newCode()
        guard case .paired(let token, let phone) = link.phones.pair(code: link.phones.code!.text, name: name, platform: platform) else { throw POSIXError(.EACCES) }
        return (phone.id, token)
    }

    func client() throws -> RawClient { try RawClient(port: link.server.port) }

    /// The bytes of a well-behaved request; `headers` replace the usual ones, and an empty one leaves it out.
    func bytes(_ method: String, _ path: String, _ token: String? = nil, _ headers: [String: String] = [:], _ body: Data = Data()) -> Data {
        var all = ["Host": "127.0.0.1:\(link.server.port)"]
        if let token { all["Authorization"] = "Bearer \(token)" }
        if method == "POST" { all.merge(["X-Aurafall": "1", "Content-Length": "\(body.count)", "Content-Type": "application/json"]) { $1 } }
        all = all.merging(headers) { $1 }.filter { !$0.value.isEmpty }
        return Data(("\(method) \(path) HTTP/1.1\r\n" + all.map { "\($0): \($1)\r\n" }.joined() + "\r\n").utf8) + body
    }

    func ask(_ method: String, _ path: String, _ token: String? = nil, _ headers: [String: String] = [:], _ body: Data = Data(), for seconds: Double = 5) async throws -> Answer {
        let client = try client()
        client.send(bytes(method, path, token, headers, body))
        return await client.answer(for: seconds)
    }

    func say(_ text: String, _ token: String, id: UUID = UUID()) async throws -> Answer {
        try await ask("POST", "/v1/say", token, ["X-Request-ID": id.uuidString], try JSONSerialization.data(withJSONObject: ["text": text]))
    }

    func claudeReplies(_ text: String) {
        agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]])
        agent.handle(["type": "result"])
    }
}

extension SharedAgentTests {
    @MainActor @Test func strangersGetNothing() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), port = scene.link.server.port
        func status(_ method: String, _ path: String, _ token: String? = phone.token, _ headers: [String: String] = [:], _ body: String = "") async throws -> Int {
            try await scene.ask(method, path, token, headers, Data(body.utf8)).status
        }
        #expect(try await status("GET", "/v1/state") == 200)
        // The address: what a rebinding site, a wrong port or a trick with two hosts would send.
        #expect(try await status("GET", "/v1/state", phone.token, ["Host": "mac.example.ts.net"]) == 200)
        #expect(try await status("GET", "/v1/state", phone.token, ["Host": "MAC.example.ts.net:443"]) == 200)
        for host in ["evil.example", "127.0.0.1", "localhost:\(port)", "127.0.0.1:1", "mac.example.ts.net.evil.example", "mac.example.ts.net:80", "evil.example, 127.0.0.1:\(port)", " "] {
            #expect(try await status("GET", "/v1/state", phone.token, ["Host": host]) == 403, "\(host)")
            #expect(try await status("GET", "/", nil, ["Host": host]) == 403, "\(host)")
        }
        let two = try scene.client()
        two.send("GET /v1/state HTTP/1.1\r\nHost: evil.example\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(phone.token)\r\n\r\n")
        #expect(await two.answer().status == 403)
        // Other sites, and the open internet through Tailscale Funnel.
        for origin in ["https://evil.example", "null", "http://mac.example.ts.net", "https://mac.example.ts.net.evil.example", "http://127.0.0.1:3000", "http://localhost:\(port)"] {
            #expect(try await status("POST", "/v1/stop", phone.token, ["Origin": origin]) == 403, "\(origin)")
        }
        #expect(try await status("POST", "/v1/stop", phone.token, ["Origin": "https://mac.example.ts.net", "Host": "mac.example.ts.net"]) == 204)
        #expect(try await status("GET", "/", nil, ["Tailscale-Funnel-Request": "?1"]) == 403)
        // A form on another page can't send this header.
        for value in ["", "0", "1,1"] { #expect(try await status("POST", "/v1/stop", phone.token, ["X-Aurafall": value]) == 403) }
        #expect(try await status("POST", "/v1/pair", nil, ["X-Aurafall": ""], "{}") == 403)
        // The invalid token must differ even when a random token starts with zero.
        let wrongToken = (phone.token.hasPrefix("0") ? "1" : "0") + phone.token.dropFirst()
        #expect(wrongToken != phone.token)
        for path in ["/v1/state", "/v1/events", "/v1/screen", "/v1/speech/x"] {
            #expect(try await status("GET", path, nil) == 401)
            #expect(try await status("GET", path, wrongToken) == 401)
        }
        for value in ["Bearer", "Bearer ", "bearer \(phone.token)", "Basic \(phone.token)", phone.token] { #expect(try await status("GET", "/v1/state", nil, ["Authorization": value]) == 401, "\(value)") }
        #expect(try await status("POST", "/v1/say", nil, ["X-Request-ID": UUID().uuidString], #"{"text":"hello"}"#) == 401)
        // Nothing that changes something is a GET, and only the web app's own files are served.
        for path in ["/v1/stop", "/v1/say", "/v1/confirm", "/v1/pair", "/v1/unpair"] { #expect(try await status("GET", path) == 405, "\(path)") }
        #expect(try await status("POST", "/v1/state") == 405)
        for path in ["/../Package.swift", "/%2e%2e/Package.swift", "/..", "//etc/passwd", "/icon-180.png/../../README.md", "/v1", "/v1/", "/v1/nothing", "/.DS_Store"] {
            #expect(try await status("GET", path) == 404, "\(path)")
        }
        #expect(scene.requests.isEmpty)
        let page = try await scene.ask("GET", "/")
        #expect(page.status == 200 && page.head.contains("default-src 'none'") && page.head.contains("nosniff") && !page.head.contains("unsafe"))
        #expect(try await scene.ask("GET", "/v1/state", phone.token).head.contains("Cache-Control: no-store"))
    }

    @MainActor @Test func badConnectionsAreClosed() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let token = try scene.pair().token, port = scene.link.server.port
        func answer(to text: String) async throws -> Int { let client = try scene.client(); client.send(text); return await client.answer().status }
        let start = "POST /v1/say HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-Aurafall: 1\r\nAuthorization: Bearer \(token)\r\nX-Request-ID: \(UUID())\r\n"
        // Refused before any of the body has been sent.
        for length in ["\(Wave.maxBytes + 1)", "99999999999"] { #expect(try await answer(to: start + "Content-Length: \(length)\r\n\r\n") == 413) }
        for length in ["-5", "99999999999999999999999", "5, 5", "0x10", "5\r\nContent-Length: 6", "٣"] { #expect(try await answer(to: start + "Content-Length: \(length)\r\n\r\n") == 400, "\(length)") }
        #expect(try await answer(to: start + "Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n") == 411)
        #expect(try await answer(to: "nonsense\r\n\r\n") == 400)
        #expect(try await answer(to: start + "Content-Type: audio/wav\r\nContent-Length: 4\r\n\r\nRIFF") == 415)
        #expect(try await answer(to: start + "Content-Type: application/json\r\nContent-Length: 4\r\n\r\nnull") == 400)
        // Another copy of Aurafall doesn't quietly share the port.
        await #expect(throws: (any Error).self) { try await PhoneServer().start(port: port) }
        // Endless headers.
        let endless = try scene.client()
        endless.send("GET / HTTP/1.1\r\n" + String(repeating: "X-Filler: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n", count: 1000))
        #expect(await endless.answer().status == 431)
        // Slow ones: no headers, half the headers, and a body that doesn't come.
        scene.link.server.deadlines = .init(head: 0.4, body: 0.4, answer: 5, linger: 0.4)
        for said in ["", "GET /v1/state HTT", start, start + "Content-Length: 50\r\n\r\n{\"te"] {
            let client = try scene.client(), began = Date()
            client.send(said)
            let (data, ended) = await client.read(for: 4)
            #expect(ended && data.isEmpty && Date().timeIntervalSince(began) < 2, "\(said)")
        }
        // Keeps sending after its answer.
        let chatty = try scene.client()
        chatty.send("GET / HTTP/1.1\r\nHost: evil.example\r\n\r\n")
        let began = Date()
        while chatty.send(String(repeating: "x", count: 1000)), Date().timeIntervalSince(began) < 5 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(Date().timeIntervalSince(began) < 3)
        // Too many at once: the extra ones are turned away, and later ones get in again.
        scene.link.server.deadlines = .init(head: 1, body: 1, answer: 5, linger: 0.4)
        let crowd = try (0..<PhoneServer.maxConnections + 10).map { _ in try scene.client() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await crowd.last!.read(for: 0.3).ended)
        #expect(await AppControl.waitUntil(5) { scene.link.server.connectionCount == 0 })
        crowd.forEach { $0.hangUp() }
        #expect(try await scene.ask("GET", "/v1/state", token).status == 200)
        #expect(scene.requests.isEmpty)
    }

    @MainActor @Test func phonesPairOverTheNetwork() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phones = scene.link.phones
        func pair(_ code: String) async throws -> Answer {
            try await scene.ask("POST", "/v1/pair", nil, [:], try JSONSerialization.data(withJSONObject: ["code": code, "name": "Test phone", "platform": "web"]))
        }
        #expect(try await pair("abcdefghjk").status == 403)
        #expect(try await scene.ask("POST", "/v1/pair", nil, [:], Data("[1]".utf8)).status == 400)
        phones.newCode()
        let code = try #require(phones.code?.text), both = try await (pair(code), pair(code.uppercased()))
        #expect(both.0.status == 200 && both.1.status == 403)
        let token = try #require(both.0.json["token"] as? String)
        #expect(token.count == 64 && both.0.json["mac"] as? String != nil)
        #expect(try await scene.ask("GET", "/v1/state", token).json["label"] as? String == "Ready")
        Voice.isScreenLocked = { true }
        #expect(try await scene.ask("GET", "/v1/state", token).json["label"] as? String == "Your Mac is locked")
        phones.newCode()
        for i in 1...7 { #expect(try await pair("aaaaaaaaa\(i)").status == (i < 5 ? 403 : 429)) }
        #expect(phones.code == nil && phones.all.count == 1)
        #expect(try await scene.ask("POST", "/v1/unpair", token).status == 204)
        #expect(phones.all.isEmpty)
        #expect(try await scene.ask("GET", "/v1/state", token).status == 401)
    }

    /// Copies of a request, a lost answer and a broken upload: it is done once.
    @MainActor @Test func aRequestIsDoneOnce() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other")
        var heard = 0
        scene.link.hear = { samples in heard += 1; try? await Task.sleep(for: .milliseconds(300)); return samples.count > 100 ? "Hey Jarvis, make a haiku about rain" : nil }
        let wav = Wave.encode([Float](repeating: 0.2, count: 16_000), rate: 16_000), id = UUID()
        let request = scene.bytes("POST", "/v1/say", phone.token, ["X-Request-ID": id.uuidString, "Content-Type": "audio/wav"], wav)
        // The network goes in the middle of the upload, then right after it, then three copies arrive together.
        let cut = try scene.client()
        cut.send(request.prefix(5000)); try await Task.sleep(for: .milliseconds(50)); cut.hangUp()
        let lost = try scene.client()
        lost.send(request); try await Task.sleep(for: .milliseconds(100)); lost.hangUp()
        let copies = try (0..<3).map { _ in try scene.client() }
        copies.forEach { $0.send(request) }
        for copy in copies {
            let answer = await copy.answer()
            #expect(answer.status == 200 && answer.json["status"] as? String == "accepted" && answer.json["heard"] as? String == "make a haiku about rain")
        }
        #expect(heard == 1 && scene.requests == ["You: make a haiku about rain"])
        scene.claudeReplies("Done.")
        #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": id.uuidString, "Content-Type": "audio/wav"], wav).status == 200)
        #expect(scene.requests.count == 1 && scene.session.phase == .idle)
        // The number only counts for the phone that used it.
        #expect(try await scene.say("something else", other.token, id: id).json["heard"] as? String == "something else")
        #expect(scene.requests.count == 2)
        #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": "1"], Data(#"{"text":"hi"}"#.utf8)).status == 400)
        // Silence, and what failed can be tried again under the same number.
        let quiet = Wave.encode([0, 0], rate: 16_000), again = UUID()
        #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"], quiet).json["status"] as? String == "nothing")
        scene.link.canHear = { false }
        #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": again.uuidString, "Content-Type": "audio/wav"], wav).status == 503)
        scene.link.canHear = { true }
        #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": again.uuidString, "Content-Type": "audio/wav"], wav).status == 200)
        #expect(scene.requests.count == 3)
        #expect(try await scene.say("Stop.", phone.token).json["status"] as? String == "stopped")
        #expect(scene.session.phase == .idle)
    }

    @MainActor @Test func aReplyCanBeHeardWhileItIsMade() async throws {
        let scene = try await PhoneScene(voice: true)
        defer { scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other")
        struct Broken: Error {}
        /// The next reply is made as `work` says; returns its number.
        func reply(_ text: String, _ work: @escaping PhoneSpeech.Reader) async throws -> String {
            scene.link.voice = { work }
            _ = try await scene.say("make a haiku", phone.token)
            scene.claudeReplies(text)
            return try #require(scene.link.state(for: phone.id)["speech"] as? String)
        }
        /// Takes the pieces apart: the sound, and what the phone has to read itself once it is complete.
        @Sendable nonisolated func read(_ data: Data) -> (sound: Data, rest: String?) {
            var sound = Data(), at = data.range(of: Data("\r\n\r\n".utf8))?.upperBound ?? data.endIndex
            while at + 5 <= data.endIndex {
                let size = data[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }, piece = data[(at + 5)...].prefix(size)
                guard piece.count == size else { break }
                if data[at] == 0 { return (sound, String(decoding: piece, as: UTF8.self)) }
                sound += piece
                at += 5 + size
            }
            return (sound, nil)
        }
        let (gate, open) = AsyncStream<Void>.makeStream(), first = [Float](repeating: 0.1, count: 20_000), second = [Float](repeating: -0.2, count: 3)
        let id = try await reply("One. Two.") { _, part in
            part(first)
            for await _ in gate { break }
            part(second)
        }
        let client = try scene.client()
        client.send(scene.bytes("GET", "/v1/speech/\(id)/parts", phone.token))
        let begun = read(await client.read(for: 3) { read($0).sound.count >= 40_000 }.data)
        #expect(begun.sound == Wave.bytes(first) && begun.rest == nil)   // before the second sentence exists
        open.yield()
        let all = Wave.bytes(first + second), whole = try await scene.ask("GET", "/v1/speech/\(id)", phone.token)
        #expect(whole.body == Wave.file(all, rate: PhoneSpeech.rate))   // as before, for other apps
        func parts(_ id: String, _ token: String, from: String? = nil) async throws -> Answer { try await scene.ask("GET", "/v1/speech/\(id)/parts", token, from.map { ["X-From": $0] } ?? [:]) }
        func heard(_ answer: Answer) -> (sound: Data, rest: String?) { read(Data("\r\n\r\n".utf8) + answer.body) }
        let asked = Date()
        #expect(heard(try await parts(id, phone.token)) == (all, ""))
        #expect(Date().timeIntervalSince(asked) < 2)   // it hangs up after the last piece
        #expect(heard(try await parts(id, phone.token, from: "39990")) == (Data(all[39990...]), ""))   // after a break in the network
        #expect(heard(try await parts(id, phone.token, from: "999998")) == (Data(), ""))
        for wrong in ["-2", "1", "x"] { #expect(try await parts(id, phone.token, from: wrong).status == 400) }
        let small = try await scene.ask("GET", "/v1/speech/\(id)/parts", phone.token, ["X-Sound": "adpcm", "X-From": "36000"]).body   // in a quarter of the space
        let size = small[1..<5].reduce(0) { $0 << 8 | Int($1) }
        #expect(small[0] == 2 && size < 1100 && Wave.unpack(small[5..<5 + size]).count == all.count - 36_000)
        #expect(try await parts(id, other.token).status == 404)
        #expect(try await parts("x", phone.token).status == 404)

        // A phone that shows what is being said gets each sentence's words just before its sound.
        let told = try await reply("The first one is long enough. The second one is as well.") { _, part in part(first); part(first) }
        func tale(from: Int) async throws -> [String] {
            let data = try await scene.ask("GET", "/v1/speech/\(told)/parts", phone.token, ["X-Says": "1", "X-From": "\(from)"]).body
            var at = data.startIndex, tale: [String] = []
            while at + 5 <= data.endIndex {
                let size = data[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }, body = data[(at + 5)...].prefix(size)
                tale.append(data[at] == 1 ? "\(size)" : String(decoding: body, as: UTF8.self))
                at += 5 + size
            }
            return tale
        }
        #expect(try await tale(from: 0) == ["The first one is long enough.", "12000", "12000", "12000", "4000", "The second one is as well.", "12000", "12000", "12000", "4000", ""])
        #expect(try await tale(from: 44_000) == ["The second one is as well.", "12000", "12000", "12000", ""])
        #expect(heard(try await parts(told, phone.token)) == (Wave.bytes(first + first), ""))   // older apps only get the sound

        // What the Mac can't say, the phone reads; what was already heard isn't said twice.
        let silent = try await reply("Not said.") { _, _ in throw Broken() }
        #expect(heard(try await parts(silent, phone.token)) == (Data(), "Not said."))
        #expect(try await scene.ask("GET", "/v1/speech/\(silent)", phone.token).status == 404)
        let cut = try await reply("Half said.") { _, part in part(second); throw Broken() }
        #expect(heard(try await parts(cut, phone.token)) == (Wave.bytes(second), ""))
    }

    @MainActor @Test func theReplyGoesToThePhoneThatAsked() async throws {
        let scene = try await PhoneScene(voice: true)
        defer { scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other")
        func state(_ token: String) async throws -> [String: Any] { try await scene.ask("GET", "/v1/state", token).json }
        let events = try scene.client()
        events.send(scene.bytes("GET", "/v1/events", phone.token))
        #expect(try await scene.say("make a haiku", phone.token).status == 200)
        #expect(try await state(phone.token)["phase"] as? String == "thinking")
        // Only the newest state is sent, so a reply right now could leave this one out.
        let first = String(decoding: await events.read(for: 3) { String(decoding: $0, as: UTF8.self).contains("\"thinking\"") }.data, as: UTF8.self)
        #expect(first.contains("text/event-stream") && first.contains("event: state\ndata: {") && first.contains("\"thinking\""))
        scene.claudeReplies("Here it is.")
        let mine = try await state(phone.token), theirs = try await state(other.token)
        #expect(mine["phase"] as? String == "idle" && mine["heard"] as? String == "make a haiku" && mine["reply"] as? String == "Here it is.")
        #expect(theirs["reply"] is NSNull && theirs["heard"] is NSNull && theirs["speech"] is NSNull)
        #expect(Set(mine.keys) == ["seq", "phase", "label", "lang", "heard", "reply", "question", "confirm", "speech", "away", "auto"])
        let id = try #require(mine["speech"] as? String), sound = try await scene.ask("GET", "/v1/speech/\(id)", phone.token)
        #expect(sound.status == 200 && sound.body.prefix(4) == Data("RIFF".utf8) && sound.body.count == 44 + 2 * "Here it is.".count)
        #expect(try await scene.ask("GET", "/v1/speech/\(id)", other.token).status == 404)
        let stream = await events.read(for: 3) { String(decoding: $0, as: UTF8.self).contains(id) }
        #expect(String(decoding: stream.data, as: UTF8.self).contains(id))

        // Its questions are answered from the phone too.
        let asked = Task { await scene.session.ask("Which file?") }
        #expect(await AppControl.waitUntil(3) { scene.session.phase == .asking("Which file?") })
        #expect(try await state(phone.token)["question"] as? String == "Which file?")
        #expect(try await scene.say("The second one", phone.token).status == 200)
        #expect(await asked.value == "The second one")

        scene.claudeReplies("On it.")

        // A request at the Mac takes over.
        scene.session.submit("make a limerick")
        #expect(scene.link.origin == nil)
        scene.claudeReplies("Private.")
        #expect(try await state(phone.token)["reply"] is NSNull)

        // Until the user leaves the Mac: then the phone they used last is told what comes of it.
        scene.session.submit("make a limerick")
        scene.link.takeOver()
        #expect(scene.link.origin == other.id)
        scene.claudeReplies("There once was a Mac.")
        #expect(try await state(other.token)["reply"] as? String == "There once was a Mac.")
        #expect(try await state(phone.token)["reply"] is NSNull)

        // Without the natural voice, the phone reads the reply itself.
        scene.link.voice = { nil }
        _ = try await scene.say("make a sonnet", phone.token)
        scene.claudeReplies("Here.")
        let plain = try await state(phone.token)
        #expect(plain["reply"] as? String == "Here." && plain["speech"] is NSNull)

        // Nobody sees there what happened, so having chosen to hear just "Done." only counts at the Mac.
        scene.settings.briefReplies = Teaching.Brief.done.rawValue
        Tools.standIn = { _, _ in ToolResult(text: "Opened Notes.") }
        defer { scene.settings.briefReplies = Teaching.Brief.full.rawValue; Tools.standIn = nil }
        _ = try await scene.say("open Notes", phone.token)
        #expect(await AppControl.waitUntil(3) { scene.session.isFree })
        #expect(try await state(phone.token)["reply"] as? String == "Opened Notes.")
    }

    /// Whatever a phone asked for waits for a yes, and never goes ahead by itself.
    @MainActor @Test func aPhonesRequestNeedsAYes() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), session = scene.session
        func begin() async throws -> (Task<Bool, Never>, String) {
            _ = try await scene.say("tell Sam I'm late", phone.token)
            let answer = Task { await session.confirm("Send this to Sam", seconds: 0.2) }
            #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
            let waiting = try #require(try await scene.ask("GET", "/v1/state", phone.token).json["confirm"] as? [String: String])
            #expect(waiting["what"] == "Send this to Sam")
            return (answer, try #require(waiting["id"]))
        }
        func reply(_ id: String, _ approve: Any) async throws -> Int { try await scene.ask("POST", "/v1/confirm", phone.token, [:], try JSONSerialization.data(withJSONObject: ["id": id, "approve": approve])).status }

        var (answer, id) = try await begin()
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.confirmID != nil)   // the Mac's own countdown would be over
        #expect(try await reply(UUID().uuidString, true) == 409)
        #expect(try await reply(id, "yes") == 400)
        #expect(try await reply(id, true) == 204)
        #expect(await answer.value)
        #expect(try await reply(id, true) == 409)

        (answer, id) = try await begin()
        #expect(try await reply(id, false) == 204)
        #expect(await !answer.value)

        // By voice, so no hands are needed. More than a yes or no is a new request, and not a yes.
        for (said, isYes) in [("Yes.", true), ("No!", false), ("Yes, but to Maya instead", false)] {
            (answer, _) = try await begin()
            let before = scene.requests.count
            #expect(try await scene.say(said, phone.token).status == 200)
            #expect(await answer.value == isYes)
            #expect(scene.requests.count == (said.count > 5 ? before + 1 : before), "\(said)")
        }

        // Someone at the Mac can answer too, and the phone still hears how it ends. Asking for something else there is a no.
        for (said, isYes) in [("Yes", true), ("make a haiku", false)] {
            (answer, _) = try await begin()
            session.submit(said)
            #expect(await answer.value == isYes)
            #expect(scene.link.origin == (isYes ? phone.id : nil))
        }

        PhoneLink.confirmSeconds = 0.3
        _ = try await scene.say("delete it", phone.token)
        let silence = Task { await session.confirm("Delete it", seconds: 0.1) }
        #expect(await !silence.value)
        // At the Mac it still goes ahead by itself, once what the phone asked for is over, unless the user has left or leaves now.
        session.stop()
        session.submit("make a haiku")
        #expect(await session.confirm("Send it", seconds: 0.2))
        let left = Task { await session.confirm("Send it", seconds: 0.3) }
        #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
        Away.isUserGone = { true }
        #expect(await !left.value)
        #expect(await !session.confirm("Send it", seconds: 0.1))
    }

    /// With "Only my voice" on. "Stop" counts from anyone, and in doubt nothing is done.
    @MainActor @Test func aStrangersVoiceCanOnlyStop() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let token = try scene.pair().token, sound = Wave.encode([Float](repeating: 0.1, count: 1600), rate: 16_000), report = scene.link.report
        defer { scene.link.report = report }
        scene.link.report = { _ in (0.312, 0.37, false) }
        for (said, who, status) in [("send it to everyone", VoiceCheck.Verdict.someoneElse, "notYou"), ("send it", .unsure, "notYou"), ("stop", .someoneElse, "stopped"), ("make a haiku", .owner, "accepted")] {
            (scene.link.hear, scene.link.words) = ({ _ in said }, { (try await $1($0), who) })
            let answer = try await scene.ask("POST", "/v1/say", token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"], sound)
            #expect(answer.json["status"] as? String == status, "\(said)")
            #expect((answer.json["like"] as? Int, answer.json["needed"] as? Int) == (status == "notYou" ? (31, 37) : (nil, nil)), "\(said)")   // for the list on the phone
        }
        #expect(scene.requests == ["You: make a haiku"])
    }

    /// Work a phone has a part in never goes ahead by itself, whoever asks for something meanwhile. What is only the Mac's still does.
    @MainActor @Test func aPhonesPartInTheWorkCountsToTheEnd() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other"), session = scene.session, agent = scene.agent
        /// Whether a confirmation goes ahead with nobody answering.
        func goesAhead() async -> Bool {
            let answer = Task { await session.confirm("Send it", seconds: 0.1) }
            _ = await AppControl.waitUntil(1) { session.confirmID != nil }
            if await AppControl.waitUntil(0.5, { session.confirmID == nil }) { return await answer.value }
            session.resolveConfirm(false)
            return await answer.value
        }
        func fresh() { session.stop(); session.submit("make a haiku") }
        fresh()
        #expect(await goesAhead())

        // Typed at the Mac while the phone's request is being done.
        session.stop()
        _ = try await scene.say("tell Sam I'm late", phone.token)
        session.submit("make a limerick")
        #expect(scene.link.origin == nil)
        #expect(await !goesAhead())
        // Claude may take the second message for a turn of its own, after a moment in which nothing seems to go on.
        scene.claudeReplies("Done.")
        #expect(session.phase == .idle)
        #expect(await !goesAhead())
        session.phase = .idle
        session.submit("make a sonnet")
        #expect(await !goesAhead())
        fresh()
        session.stop()

        // The other way round: the phone joins in with what was asked at the Mac, and then the Mac again.
        session.submit("make a haiku")
        _ = try await scene.say("tell Sam I'm late", phone.token)
        session.submit("make a limerick")
        #expect(await !goesAhead())

        // While Claude checks what it did for the phone: typed, and spoken with a pause in the middle.
        for isSpoken in [false, true] {
            session.stop()
            _ = try await scene.say("tell Sam I'm late", phone.token)
            _ = agent.tell("I told Sam.")
            #expect(agent.isChecking && session.isFree)
            if isSpoken {
                session.startEarly("make a")
                #expect(!agent.isChecking)
                agent.cancelEarly()
                session.startEarly("make a limerick")
            }
            session.submit("make a limerick")
            #expect(await !goesAhead(), "spoken: \(isSpoken)")
        }

        // It can be answered at the Mac, but not by a phone that isn't shown it.
        for (said, token, isYes) in [("yes", nil, true), ("no", nil, false), ("yes", phone.token, false), ("yes", other.token, false)] as [(String, String?, Bool)] {
            session.stop()
            _ = try await scene.say("tell Sam I'm late", phone.token)
            session.submit("make a limerick")
            let answer = Task { await session.confirm("Send it", seconds: 0.1) }
            #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
            #expect(scene.link.state(for: phone.id)["confirm"] is NSNull)
            if let token { _ = try await scene.say(said, token) } else { session.submit(said) }
            #expect(await answer.value == isYes, "\(said)")
        }
    }

    /// After the phone's work is over, the Mac's own requests are as before.
    @MainActor @Test func theMacsOwnRequestsStillGoAhead() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), session = scene.session
        for isChecked in [false, true] {
            _ = try await scene.say("tell Sam I'm late", phone.token)
            if isChecked { _ = scene.agent.tell("I told Sam."); scene.claudeReplies("ok") } else { scene.claudeReplies("I told Sam.") }
            #expect(session.phase == .idle && !scene.agent.isAtWork)
            for _ in 1...2 {
                session.submit("make a haiku")
                #expect(await session.confirm("Send it", seconds: 0.1))
                scene.claudeReplies("Done.")
            }
        }
        // Spoken at the Mac during Claude's check, that request takes a yes, and the next one doesn't.
        PhoneLink.confirmSeconds = 0.3
        _ = try await scene.say("tell Sam I'm late", phone.token)
        _ = scene.agent.tell("I told Sam.")
        session.startEarly("make a haiku")
        session.submit("make a haiku")
        #expect(await !session.confirm("Send it", seconds: 0.1))
        scene.claudeReplies("Done.")
        session.submit("make a sonnet")
        #expect(await session.confirm("Send it", seconds: 0.1))
    }

    /// What is done without Claude has nobody else to ask first.
    @MainActor @Test func shortcutsFromAPhoneNeedAYesToo() async throws {
        let scene = try await PhoneScene(), session = scene.session
        var done: [String] = []
        Tools.standIn = { name, a in if name != "front_app" { done.append(name == "quick" ? a["route"] as? String ?? "" : name) }; return ToolResult(text: "Done.") }
        defer { Tools.standIn = nil; Routine.forgetAll(); scene.end() }
        let phone = try scene.pair()
        for (said, count) in [("Ask Sentient to buy milk", 1), ("Sentient: buy milk", 1), ("hey tell OS Sentient to plan my week", 1), ("press return", 1), ("hit enter", 1), ("press command enter", 1), ("press control m", 1),
                              ("type \"rm notes.txt\n\"", 1), ("press command L and press return", 2)] {
            for isYes in [false, true] {
                (done, session.phase) = ([], .idle)
                _ = try await scene.say(said, phone.token)
                #expect(await AppControl.waitUntil(3) { session.confirmID != nil }, "\(said)")
                #expect(done.count == count - 1, "\(said)")
                #expect(try await scene.say(isYes ? "yes" : "no", phone.token).status == 200)
                #expect(await AppControl.waitUntil(3) { session.phase == .idle }, "\(said)")
                #expect(done.count == (isYes ? count : count - 1), "\(said)")
            }
        }
        // "Stop" and something else instead are both a no.
        for said in ["stop", "make a haiku"] {
            (done, session.phase) = ([], .idle)
            _ = try await scene.say("Ask Sentient to buy milk", phone.token)
            #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
            _ = try await scene.say(said, phone.token)
            try await Task.sleep(for: .milliseconds(200))
            #expect(!done.contains { $0.contains("askSentient") })
            #expect(session.phase == (said == "stop" ? .idle : .thinking))
            session.stop()
        }
        // What only shows something needs no yes, and nothing does at the Mac.
        for (said, isPhone) in [("press command L", true), ("type hello", true), ("Ask Sentient to buy milk", false), ("press return", false)] {
            (done, session.phase) = ([], .idle)
            if isPhone { _ = try await scene.say(said, phone.token) } else { session.submit(said) }
            #expect(await AppControl.waitUntil(3) { !done.isEmpty }, "\(said)")
            #expect(session.confirmID == nil)
            #expect(await AppControl.waitUntil(3) { session.phase == .idle })
        }

        // A learned routine that presses return goes to Claude when a phone asks, and runs at once at the Mac.
        func step(_ tool: String, _ args: [String: Any]) -> [String: Any] { ["tool": tool, "args": args] }
        let open = step("open_app", ["name": "Slack"])
        for (last, isCareful) in [(step("press_keys", ["keys": "return"]), true), (step("type_text", ["text": "hi\n"]), true), (step("press_keys", ["keys": "cmd+k"]), false)] {
            Routine.forgetAll()
            Routine.learn(Routine(request: "greet the channel", steps: [open, last], say: "Done."))
            #expect(Routine.count == 1)
            (done, session.phase) = ([], .idle)
            _ = try await scene.say("greet the channel", phone.token)
            _ = await AppControl.waitUntil(0.5) { done.count == 2 }
            #expect(done.isEmpty == isCareful && (session.phase == .thinking) == isCareful)
            session.stop()
            done = []
            session.submit("greet the channel")
            #expect(await AppControl.waitUntil(3) { done.count == 2 })
            session.stop()
        }
    }

    @MainActor @Test func aRemovedPhoneIsOutAtOnce() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other")
        let events = try scene.client(), others = try scene.client()
        events.send(scene.bytes("GET", "/v1/events", phone.token)); others.send(scene.bytes("GET", "/v1/events", other.token))
        #expect(await !events.read(for: 2) { String(decoding: $0, as: UTF8.self).contains("\"phase\"") }.ended)
        _ = try await scene.say("make a haiku", phone.token)
        #expect(scene.session.isWorking)
        // One request is still being listened to when the phone goes.
        scene.link.hear = { _ in try? await Task.sleep(for: .milliseconds(400)); return "delete everything" }
        let late = try scene.client()
        late.send(scene.bytes("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"], Wave.encode([0.1, 0.1], rate: 16_000)))
        try await Task.sleep(for: .milliseconds(150))

        scene.link.remove(phone.id)
        #expect(await events.read(for: 2).ended)
        #expect(scene.session.phase == .idle && scene.link.origin == nil)
        #expect(try await scene.ask("GET", "/v1/state", phone.token).status == 401)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!scene.requests.contains { $0.contains("delete") })
        #expect(await !others.read(for: 0.3).ended)
        #expect(try await scene.ask("GET", "/v1/state", other.token).status == 200)

        // Streams left behind when a phone changes networks don't pile up.
        let streams = try (0..<6).map { _ in try scene.client() }
        for stream in streams { stream.send(scene.bytes("GET", "/v1/events", other.token)); _ = await stream.read(for: 1) { !$0.isEmpty } }
        #expect(await streams[0].read(for: 1).ended)
        #expect(await !streams[5].read(for: 0.3).ended)
        scene.link.close()
        #expect(await streams[5].read(for: 2).ended)
        #expect(throws: POSIXError.self) { try scene.client() }
    }

    @MainActor @Test func turningItOffTakesTheAddressDown() async throws {
        let scene = try await PhoneScene(), pretend = PretendTailscale(), link = scene.link
        defer { scene.end() }
        #expect(!scene.settings.phoneLink)
        link.tailscale.run = { arguments in try? await Task.sleep(for: .milliseconds(20)); return pretend.run(arguments) }
        await link.look().value
        #expect(link.connection == .ready && pretend.serving == PretendTailscale.ours)
        // It is turned off while the connection is being looked at, and looked at once more.
        link.look(); link.applySetting()
        await link.look().value
        #expect(pretend.serving == "{}" && !link.server.isRunning && link.connection == .checking)
        // The address was left from an earlier time, when this server couldn't start.
        pretend.serving = PretendTailscale.ours
        link.applySetting()
        await link.look().value
        #expect(pretend.serving == "{}")
    }

    @MainActor @Test func theScreenIsOnlyForPairedPhones() async throws {
        let scene = try await PhoneScene(), mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil; scene.end() }
        let picture = try await scene.ask("GET", "/v1/screen", try scene.pair().token)
        #expect(picture.status == 200 && picture.head.contains("image/jpeg") && picture.body.prefix(2) == Data([0xFF, 0xD8]))
    }
}

@MainActor @Test func stoppingDuringStartupDoesNotReopenThePhoneServer() async throws {
    let server = PhoneServer()
    defer { server.stop() }
    let stop = Task { @MainActor in server.stop() }
    do { try await server.start(port: 0) } catch is CancellationError {}
    await stop.value
    #expect(!server.isRunning)
    try await server.start(port: 0)
    #expect(server.isRunning && server.port != 0)
}
