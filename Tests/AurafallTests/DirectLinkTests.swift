import CoreVideo
import Foundation
import IrohLib
import Testing
@testable import Aurafall

/// The phone's end of a direct link, on this Mac and without the internet.
@MainActor private final class DirectPhone {
    let endpoint: Endpoint, key: String
    var mac: EndpointAddr
    private var connection: Connection?

    init(_ ticket: String) async throws {
        let secret = SecretKey.generate()
        endpoint = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), secretKey: secret.toBytes(), alpns: [], relayMode: .disabled()))
        (mac, key) = (try EndpointTicket.fromString(str: ticket).endpointAddr(), endpoint.id().description)
    }

    func stream() async throws -> BiStream {
        if connection == nil || connection?.closeReason() != nil { connection = try await endpoint.connect(addr: mac, alpn: DirectLink.protocolName) }
        return try await connection!.openBi()
    }
    var isConnected: Bool { connection?.closeReason() == nil }
    func hangUp() { try? connection?.close(errorCode: 0, reason: Data()); connection = nil }

    /// Nil if the Mac hangs up.
    func ask(_ request: Data, for seconds: Double = 5) async -> Answer? {
        do {
            let stream = try await stream(), limit = Task { try await Task.sleep(for: .seconds(seconds)); hangUp() }
            defer { limit.cancel() }
            try await stream.send().writeAll(buf: request)
            let answer = Answer(try await stream.recv().readToEnd(sizeLimit: 1 << 24))
            try? await stream.send().finish()
            return answer.status == 0 ? nil : answer
        } catch { return nil }
    }
}

/// A screen that is plain grey but for one bar that moves when told to.
final class PretendScreen: VideoSource, @unchecked Sendable {
    private let kept = NewestPicture()
    private var onNew: (@Sendable () -> Void)?, problem: Error?
    private(set) var isOn = false
    var newest: VideoPicture? { kept.value }
    func start(_ onNew: @escaping @Sendable () -> Void) async throws { (self.onNew, isOn) = (onNew, true); draw(0) }
    func stop() async { isOn = false }
    func check() async throws { if let problem { throw problem } }
    func fail() { problem = ToolError.failed("asleep") }
    func draw(_ at: Int, width: Int = 640, height: Int = 400) {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        CVPixelBufferLockBaseAddress(made!, [])
        let rows = CVPixelBufferGetBaseAddress(made!)!, wide = CVPixelBufferGetBytesPerRow(made!)
        for y in 0..<height { memset(rows + y * wide, (y / 20) % 10 == at % 10 ? 230 : 90, width * 4) }
        CVPixelBufferUnlockBaseAddress(made!, [])
        kept.put(made!, changed: 0.1)
        onNew?()
    }
}

/// Reads a live view as the Android app does.
@MainActor private final class Viewer {
    struct Picture { let number: UInt32, width: Int, height: Int, isNew: Bool, video: Data }
    enum Event { case picture(Picture), quiet, over(String), scroll(Int, picture: Int) }
    private let stream: BiStream
    init(_ stream: BiStream) { self.stream = stream }
    private func read(_ count: Int) async throws -> Data { try await stream.recv().readExact(size: UInt32(count)) }
    private func number(_ count: Int) async throws -> Int { try await read(count).reduce(0) { $0 << 8 | Int($1) } }
    func head() async throws -> String {
        var got = Data()
        while got.range(of: Data("\r\n\r\n".utf8)) == nil { got += try await read(1) }
        return String(decoding: got, as: UTF8.self)
    }
    func next() async throws -> Event {
        switch try await number(1) {
        case 1:
            let size = try await number(4), number = UInt32(try await number(4)), width = try await self.number(2), height = try await self.number(2)
            _ = try await self.number(2)
            let isNew = try await self.number(1) == 1, video = try await read(size)
            for kind in [UInt8(1), 2] { try await stream.send().writeAll(buf: Data([kind]) + withUnsafeBytes(of: number.bigEndian) { Data($0) }) }
            return .picture(Picture(number: number, width: width, height: height, isNew: isNew, video: video))
        case 3: return .scroll(try await number(4), picture: try await number(4))
        case 0: return .over(String(decoding: try await read(try await number(4)), as: UTF8.self))
        default: return .quiet
        }
    }
    /// The next one that shows something new.
    func nextNew() async throws -> Picture? { while true { switch try await next() { case .picture(let p) where p.isNew: return p; case .over: return nil; default: break } } }
    func end() async throws -> String { while true { if case .over(let why) = try await next() { return why } } }
}

extension SharedAgentTests {
    @MainActor @Test func aPhoneWatchesTheScreenAsVideo() async throws {
        let scene = try await PhoneScene(), link = scene.link, direct = link.direct, secret = SecretKey.generate().toBytes(), stored = direct.secret, watch = ScreenWatch.shared, source = watch.source, leaves = watch.leavesAfter
        (direct.isLocal, direct.secret) = (true, { secret })
        defer { (direct.isLocal, direct.secret, watch.source, watch.leavesAfter) = (false, stored, source, leaves); scene.end(); watch.end() }
        await direct.start()
        link.phones.newCode()
        let phone = try await DirectPhone(try #require(direct.ticket))
        let token = try #require(await phone.ask(scene.bytes("POST", "/v1/pair", nil, [:], Data(#"{"code":"\#(link.phones.code!.text)","name":"Pixel","platform":"android"}"#.utf8)))?.json["token"] as? String)
        func request(_ view: String) -> Data { scene.bytes("GET", "/v1/screen/video", token, ["X-Live": view]) }
        func look(_ screen: PretendScreen, _ view: String = UUID().uuidString) async throws -> Viewer {
            watch.source = { screen }
            let stream = try await phone.stream()
            try await stream.send().writeAll(buf: request(view))
            let viewer = Viewer(stream)
            #expect(try await viewer.head().hasPrefix("HTTP/1.1 200"))
            return viewer
        }
        let whole = Data([0, 0, 0, 1, 0x40])   // begins with what a decoder needs to know

        // The first picture is a whole one, the next ones only tell what has changed.
        var screen = PretendScreen(), viewer = try await look(screen)
        let first = try #require(try await viewer.nextNew())
        #expect(first.width == 640 && first.height == 400 && first.video.starts(with: whole) && watch.watcher == "Pixel")
        screen.draw(3)
        let second = try #require(try await viewer.nextNew())
        #expect(!second.video.starts(with: whole) && second.video.count < first.video.count && second.number > first.number)
        // Another display.
        screen.draw(3, width: 800, height: 500)
        let other = try #require(try await viewer.nextNew())
        #expect(other.width == 800 && other.height == 500 && other.video.starts(with: whole))
        // Words still get through meanwhile.
        #expect(await phone.ask(scene.bytes("GET", "/v1/state", token))?.status == 200)

        // A phone that measures is told which picture is the first to show its scroll; other phones aren't.
        let scrollScreen = link.scrollScreen, measured = UUID().uuidString
        defer { link.scrollScreen = scrollScreen }
        screen = PretendScreen()
        link.scrollScreen = { [screen] _ in Task { try? await Task.sleep(for: .milliseconds(50)); screen.draw(5) } }
        watch.source = { [screen] in screen }
        let stream = try await phone.stream()
        try await stream.send().writeAll(buf: scene.bytes("GET", "/v1/screen/video", token, ["X-Live": measured, "X-Scrolls": "1"]))
        let measuring = Viewer(stream)
        #expect(try await measuring.head().hasPrefix("HTTP/1.1 200"))
        _ = try await measuring.nextNew()
        let tapped = await phone.ask(scene.bytes("POST", "/v1/scroll", token, ["X-Live": measured], Data(#"{"id":41,"by":600}"#.utf8)))
        #expect(tapped?.status == 200 && ["direct", "relay"].contains(tapped?.json["way"] as? String))
        var mark: (scroll: Int, picture: Int)?, shown: Viewer.Picture?
        while shown == nil {
            switch try await measuring.next() {
            case .scroll(let id, let picture): mark = (id, picture)
            case .picture(let new) where new.isNew: shown = new
            case .over(let why): Issue.record("\(why)"); shown = first
            default: break
            }
        }
        #expect(mark?.scroll == 41 && mark?.picture == shown.map { Int($0.number) })
        viewer = try await look(screen)
        _ = try await viewer.nextNew()
        _ = await phone.ask(scene.bytes("POST", "/v1/scroll", token, ["X-Live": measured], Data(#"{"id":42,"by":600}"#.utf8)))
        while true { let event = try await viewer.next(); if case .scroll = event { Issue.record("Not asked for"); break }; if case .picture(let new) = event, new.isNew { break } }

        // The Stop button here ends it, and that view can't be opened again.
        let view = UUID().uuidString
        screen = PretendScreen()
        viewer = try await look(screen, view)
        _ = try await viewer.nextNew()
        watch.end()
        #expect(try await viewer.end() == "Somebody at your Mac ended this.")
        #expect(await phone.ask(request(view))?.status == 409)
        #expect(await AppControl.waitUntil(3) { !screen.isOn } && watch.watcher == nil)

        // So do a locked Mac, a screen that can't be seen any more, and a phone that hangs up.
        screen = PretendScreen()
        viewer = try await look(screen)
        _ = try await viewer.nextNew()
        Voice.isScreenLocked = { true }
        #expect(try await viewer.end() == "Your Mac is locked")
        #expect(await phone.ask(request(UUID().uuidString))?.status == 503)
        Voice.isScreenLocked = { false }
        viewer = try await look(screen)
        _ = try await viewer.nextNew()
        screen.fail()
        #expect(try await viewer.end().contains("couldn't take a picture"))
        (screen, watch.leavesAfter) = (PretendScreen(), 1.5)
        _ = try await look(screen).nextNew()
        phone.hangUp()
        #expect(await AppControl.waitUntil(4) { !screen.isOn && watch.watcher == nil })
        await direct.stop()
        try? await phone.endpoint.close()
    }

    @MainActor @Test func aPhoneGetsHereWithoutTailscale() async throws {
        let scene = try await PhoneScene(voice: true), link = scene.link, direct = link.direct, secret = SecretKey.generate().toBytes(), stored = direct.secret
        (direct.isLocal, direct.secret) = (true, { secret })
        defer { (direct.isLocal, direct.secret) = (false, stored); scene.end() }
        #expect(direct.ticket == nil)
        await direct.start()
        #expect(direct.state == .ready && link.isReachable)
        link.phones.newCode()
        let shown = try #require(link.pairingLink), parts = try #require(shown.firstMatch(of: #/^aurafall://pair\?link=(endpoint[a-z0-9]+)&code=([a-z0-9]{10})$/#))
        // iPhones and browsers can't take that way, so there is one through Tailscale too, with the same code.
        let tailscale = PretendTailscale()
        link.tailscale.run = { tailscale.run($0) }
        await link.look().value
        #expect(link.tailscaleLink?.wholeMatch(of: ##/https://[^/]+/#pair=(.+)/##)?.output.1 == parts.output.2)
        let phone = try await DirectPhone(String(parts.output.1)), stranger = try await DirectPhone(String(parts.output.1))
        func pairing(_ code: String) -> Data { scene.bytes("POST", "/v1/pair", nil, ["Host": ""], Data(#"{"code":"\#(code)","name":"Pixel","platform":"android"}"#.utf8)) }

        // A stranger can try a code and nothing else, not even the web app's files.
        for path in ["/", "/v1/state", "/v1/events", "/v1/screen"] { #expect(await stranger.ask(scene.bytes("GET", path, nil, ["Host": ""]))?.status ?? 404 > 400, "\(path)") }
        #expect(await stranger.ask(pairing("wrongwrong"))?.status == 403)
        let paired = try #require(await phone.ask(pairing(String(parts.output.2))))
        let token = try #require(paired.json["token"] as? String)
        #expect(paired.status == 200 && paired.json["host"] as? String == link.tailscale.host.flatMap { link.connection == .ready ? $0 : nil })
        #expect(link.phones.all.map(\.device) == [phone.key])
        #expect(await stranger.ask(pairing(String(parts.output.2)))?.status == 403)   // once only

        // From then on everything works as through Tailscale, several things at a time over one connection.
        func get(_ path: String, _ headers: [String: String] = [:]) -> Data { scene.bytes("GET", path, token, ["Host": ""].merging(headers) { $1 }) }
        #expect(await phone.ask(get("/v1/state"))?.json["phase"] as? String == "idle")
        let events = try await phone.stream()
        try await events.send().writeAll(buf: get("/v1/events"))
        var got = Data()
        func hears(_ text: String) async throws -> Bool {
            while got.range(of: Data(text.utf8)) == nil { let more = try await events.recv().read(sizeLimit: 1 << 16); if more.isEmpty { return false }; got += more }
            return true
        }
        #expect(try await hears(#""phase":"idle""#))
        #expect(await phone.ask(scene.bytes("POST", "/v1/say", token, ["Host": "", "X-Request-ID": UUID().uuidString], Data(#"{"text":"make a haiku"}"#.utf8)))?.json["status"] as? String == "accepted")
        #expect(try await hears(#""phase":"thinking""#))
        scene.claudeReplies("Here it is.")
        #expect(try await hears("Here it is."))
        let id = try #require(link.state(for: link.phones.all[0].id)["speech"] as? String)
        #expect(await phone.ask(get("/v1/speech/\(id)"))?.body.count == 44 + 2 * "Here it is.".count)
        #expect(await phone.ask(get("/v1/speech/\(id)/parts"))?.status == 200)
        #expect(await phone.ask(get("/"))?.status == 404)
        #expect(direct.way(of: phone.key) == .direct)

        // After sleep it may have to start afresh, and that may fail the first time. It is the same Mac then, and the phone comes back by itself.
        direct.secret = { throw ToolError.failed("The key can't be read.") }
        await direct.renew()
        #expect(direct.state != .ready && direct.ticket == nil)
        direct.secret = { secret }
        await direct.renew()
        #expect(direct.state == .ready)
        #expect(await AppControl.waitUntil(3) { !phone.isConnected })
        let anew = try #require(direct.ticket)
        #expect(try EndpointTicket.fromString(str: anew).endpointAddr().id().description == phone.mac.id().description)
        for one in [phone, stranger] { one.mac = try EndpointTicket.fromString(str: anew).endpointAddr() }   // here, without a relay, its port is another one now
        #expect(await phone.ask(get("/v1/state"))?.status == 200)

        // Its token is worth nothing on another device, nor is a token from there worth anything here.
        #expect(await stranger.ask(get("/v1/state"))?.status == 401)
        let other = try scene.pair()
        #expect(await phone.ask(scene.bytes("GET", "/v1/state", other.token, ["Host": ""]))?.status == 401)
        #expect(try await scene.ask("GET", "/v1/state", token).status == 200)   // but it may come through Tailscale instead

        // Paired once more it is the same phone, and once removed it is a stranger.
        link.phones.newCode()
        #expect(await phone.ask(pairing(link.phones.code!.text))?.status == 200)
        let again = link.phones.all.filter { $0.device == phone.key }
        #expect(again.count == 1 && link.phones.phone(withToken: token) == nil)
        link.remove(again[0].id)
        #expect(await AppControl.waitUntil(5) { direct.way(of: phone.key) == nil })
        #expect(await phone.ask(get("/v1/state"))?.status ?? 401 == 401)

        await direct.stop()
        #expect(direct.state == .off && direct.ticket == nil)
        #expect(await AppControl.waitUntil(3) { !phone.isConnected })
        await direct.start()   // the same Mac again
        #expect(direct.ticket.map { (try? EndpointTicket.fromString(str: $0).endpointAddr().id().description) == phone.mac.id().description } == true)
        await direct.stop()
        for one in [phone, stranger] { try? await one.endpoint.close() }
    }
}
