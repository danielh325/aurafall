import Foundation
import Synchronization

/// The Mac answered, and the answer is no. Trying again won't help.
nonisolated struct Refused: Error, Equatable {
    var status: Int
    var message: String
}

/// No answer yet. `why` is the Mac's own reason, e.g. that it is still getting ready; without one, Aurafall isn't open there.
nonisolated struct NotReady: Error, Equatable { var why: String? }

/// The Mac's screen as an image file. Without a `tag` the Mac is an older one that doesn't wait for changes.
nonisolated struct Picture {
    var tag: String?
    var file: Data
}

/// Something said to the Mac, perhaps in answer to `confirm`. Keeps its id for every try, so it never runs twice.
nonisolated struct Request: Equatable {
    var id = UUID().uuidString
    var born = Date.now
    var uploaded = 0
    var handsFree = false
    var locked = false
    var nameEnds: Int?
    var seesCountdown = false
    let type: String
    let body: Data
    let confirm: Confirm?
    let lang: Lang
    var isSpoken: Bool { type == "audio/wav" }

    init(spoken samples: [Int16], confirm: Confirm? = nil, lang: Lang = .en) { (type, body, self.confirm, self.lang) = ("audio/wav", wav(samples), confirm, lang) }
    init(typed text: String, lang: Lang = .en) { (type, body, confirm, self.lang) = ("application/json", json(["text": text]), nil, lang) }

    /// How long to try, at most 2 minutes. The Mac only knows for 10 what it has already done, so half a minute before that it's over.
    func timeLeft(at now: Date = .now) -> TimeInterval { min(max(born.addingTimeInterval(570).timeIntervalSince(now), 0), 120) }

    /// How many milliseconds ago the talking ended or the text was sent. So the Mac knows if it heard the same sentence itself, and what a late yes was about.
    func spokenAgo(at now: Date = .now) -> Int { Int(min(max(now.timeIntervalSince(born), 0), 600) * 1_000) }
}

nonisolated private func json(_ fields: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: fields)) ?? Data() }

/// Seconds since the phone started, also counting those it slept.
nonisolated func uptime() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

/// Repeats `attempt` until the Mac answers, or returns nil after `limit` seconds. `pause` may return early, e.g. when the network is back.
func untilAnswered<T>(
    within limit: TimeInterval, now: () -> TimeInterval = uptime, pause: (TimeInterval) async -> Void, attempt: (TimeInterval) async throws -> T
) async throws -> T? {
    let end = now() + limit
    var wait = 0.5
    while true {
        let left = end - now()
        if left <= 0 { return nil }
        do { return try await attempt(left) } catch let no as Refused { throw no } catch { try Task.checkCancellation() }   // no answer; the caller tells the user
        await pause(min(wait, max(end - now(), 0)))
        try Task.checkCancellation()
        wait = min(wait * 2, 8)
    }
}

/// "Phone protocol, version 1" from docs/ecosystem.md. A refusal is `Refused`, every other error means no answer.
final class Mac {
    /// The Mac sends at least a comment every 15 s.
    static let silence: TimeInterval = 40
    private static let patience: TimeInterval = 30

    private let primary: Direct?
    private(set) var fallbackHost: String?
    private var retryDirectAt = 0.0
    var direct: Direct? { uptime() >= retryDirectAt ? primary : nil }

    /// Only fail over before writing a request. Pairing itself always uses the scanned route.
    private func prepare() async throws {
        guard let direct, fallbackHost != nil else { return }
        do { try await direct.prepare() }
        catch {
            try Task.checkCancellation()
            retryDirectAt = uptime() + 60
        }
    }
    private let address: String
    private let token: String?
    private var wires: [Wire] = []
    private var pictures: Wire?

    init(_ address: String, token: String? = nil, ticket: String? = nil, key: Data? = nil) {
        if let ticket, let key {
            primary = Direct(ticket: ticket, key: key)
            if let host = URL(string: address)?.host, PairingLink.isTailnet(host), address == "https://" + host, token != nil {
                fallbackHost = host
            }
            self.address = fallbackHost == nil ? "https://direct.invalid" : address
        } else {
            primary = nil
            self.address = address
        }
        self.token = token
    }

    /// Returns the token and the Mac's name.
    func pair(code: String, name: String) async throws -> (token: String, name: String?) {
        struct Paired: Decodable {
            var token: String
            var mac: String?
            var host: String?
        }
        let paired = try JSONDecoder().decode(Paired.self, from: await post("pair", json(["code": code, "name": name, "platform": "ios"])))
        if primary != nil, let host = paired.host?.lowercased(), PairingLink.isTailnet(host) { fallbackHost = host }
        return (paired.token, paired.mac)
    }

    func say(_ request: Request, within left: TimeInterval) async throws -> Answer {
        var headers = ["X-Request-ID": request.id, "X-Language": request.lang.rawValue, "X-Spoken-Ago": String(request.spokenAgo())]
        headers["X-Parts"] = "1"
        headers["X-Knows"] = request.seesCountdown ? "aside, countdown" : "aside"
        if request.isSpoken && (!request.handsFree || request.nameEnds != nil) { headers["X-Called"] = "1" }   // surely meant for the Mac
        if request.handsFree { headers["X-By-Itself"] = "1" }
        if request.locked { headers["X-Locked"] = "1" }
        if request.isSpoken && UserDefaults.standard.bool(forKey: "pauseVoiceLearning") { headers["X-Pause-Learning"] = "1" }
        if let end = request.nameEnds { headers["X-Name-Ends"] = String(end) }
        if request.uploaded > 0 {
            headers["X-Offset"] = String(request.uploaded)
            do {
                let tail = Data(request.body.dropFirst(44 + request.uploaded))
                return try JSONDecoder().decode(Answer.self, from: await post("say", tail, type: Self.pcm, headers: headers, within: left))
            } catch let no as Refused where no.status == 409 || no.status == 415 {
                headers["X-Offset"] = nil
            }
        }
        return try JSONDecoder().decode(Answer.self, from: await post("say", request.body, type: request.type, headers: headers, within: left))
    }

    private static let pcm = "audio/x-jarvis-pcm"

    /// False once this Mac has shown that it can't tell whether a sentence is whole.
    private(set) var judges = true

    func audio(_ data: Data, id: String, lang: Lang, offset: Int, preview: Bool) async throws {
        _ = try await live("audio", data, ["X-Request-ID": id, "X-Language": lang.rawValue, "X-Offset": String(offset), "X-Preview": preview ? "1" : "0"])
    }

    /// Whether what was sent up to byte `offset` sounds like a whole sentence.
    func isWhole(_ id: String, at offset: Int) async throws -> Bool {
        struct Judged: Decodable { var whole: Bool }
        return try JSONDecoder().decode(Judged.self, from: await live("audio/whole", Data(), ["X-Request-ID": id, "X-Offset": String(offset)])).whole
    }

    private func live(_ path: String, _ data: Data, _ headers: [String: String]) async throws -> Data {
        do { return try await post(path, data, type: Self.pcm, headers: headers, within: 1.5) } catch let no as Refused where no.status == 404 {
            judges = false   // an older Mac
            throw no
        }
    }

    /// Tells the Mac that this iPhone has heard its name and answers, so that the Mac doesn't. An older one may answer itself, and then this is true.
    func verifyGreeting(_ samples: [Int16]) async throws -> Bool {
        let clip = Array(samples.suffix(2 * sampleRate))
        let data = try await post("wake", wav(clip), type: "audio/wav",
                                  headers: ["X-Nearly": "1", "X-Answers": "1"], within: 2)
        return try JSONDecoder().decode(Answer.self, from: data).status == "yes"
    }

    func called() async throws -> Bool {
        try JSONDecoder().decode(Answer.self, from: await post("called", headers: ["X-Answers": "1"], within: 1.6)).status == "mac"
    }

    /// Whether what was heard over the reply `id` are the words of somebody who may interrupt it. An older Mac can't tell. `isSure`: this iPhone knows how a reply sounds there.
    func overheard(_ words: [Int16], over id: String, lang: Lang, isSure: Bool) async throws -> Bool {
        struct Judged: Decodable { var theirs: Bool }
        let headers = ["X-Speech": id, "X-Language": lang.rawValue, "X-Sure": isSure ? "1" : "0"]
        return try JSONDecoder().decode(Judged.self, from: await post("overheard", words.withUnsafeBytes { Data($0) }, type: Self.pcm, headers: headers, within: 2.5)).theirs
    }

    func acknowledge(_ id: UUID) async throws { _ = try await post("agent-alert/ack", json(["id": id.uuidString])) }

    func confirm(_ id: String, _ approve: Bool, within left: TimeInterval) async throws { _ = try await post("confirm", json(["id": id, "approve": approve]), within: left) }
    func stop(within left: TimeInterval) async throws { _ = try await post("stop", within: left) }
    struct UnlockReply: Decodable {
        let challenge: Data?
        let approval: Bool?
        let unlocked: Bool?
    }

    func belongs(to paired: Paired) -> Bool { token == paired.token }

    func faceUnlock(_ field: String, _ value: Data) async throws -> UnlockReply {
        try JSONDecoder().decode(UnlockReply.self, from: await post("unlock", json([field: value.base64EncodedString()])))
    }

    func unpair() async throws { _ = try await post("unpair", within: 5) }

    // MARK: Voice

    func voice(within left: TimeInterval) async throws -> VoiceState {
        try await prepare()
        return try JSONDecoder().decode(VoiceState.self, from: await once { try await answer(to: ask("voice", within: left), on: $0).file })
    }

    /// Only after making sure that the owner of this iPhone holds it.
    func beginVoice(mandarin: Bool, within left: TimeInterval) async throws -> VoiceLessons {
        try JSONDecoder().decode(VoiceLessons.self, from: await post("voice/begin", json(["owner": true, "mandarin": mandarin]), within: left))
    }

    func readAloud(_ training: String, _ n: Int, _ samples: [Int16], within left: TimeInterval) async throws -> ReadAloud {
        let headers = ["X-Training": training, "X-Index": String(n)]
        return try JSONDecoder().decode(ReadAloud.self, from: await post("voice/sentence", wav(samples), type: "audio/wav", headers: headers, within: left))
    }

    func learnVoice(_ training: String, within left: TimeInterval) async throws -> VoiceLearned {
        try JSONDecoder().decode(VoiceLearned.self, from: await post("voice/learn", headers: ["X-Training": training], within: left))
    }

    /// Waits up to 20 s for settings unlike those with this tag, nil if they stayed the same.
    func settings(unlike tag: String?, language: String) async throws -> MacSettings? {
        try await prepare()
        var request = ask("settings", within: Self.patience)
        request.setValue(language, forHTTPHeaderField: "X-Language")
        request.setValue(tag, forHTTPHeaderField: "If-None-Match")
        let body = try await once { try await answer(to: request, on: $0).file }
        return body.isEmpty ? nil : try JSONDecoder().decode(MacSettings.self, from: body)
    }

    func change(_ fields: [String: Any], id: String, language: String, within left: TimeInterval) async throws -> ControlAnswer {
        try JSONDecoder().decode(ControlAnswer.self, from: await post("settings/change", json(fields), headers: ["X-Request-ID": id, "X-Language": language], within: left))
    }

    func speech(_ id: String) async throws -> Data {
        try await prepare()
        return try await once { try await answer(to: ask("speech/\(id)", within: 15), on: $0).file }
    }

    /// The next picture of the screen that isn't the one tagged `after`, or nil if nothing changes for a while. `view` is the same as long as somebody looks.
    func watch(_ view: String, after tag: String?) async throws -> Picture? {
        try await prepare()
        var request = ask("screen", within: Self.patience)
        request.setValue(view, forHTTPHeaderField: "X-Live")
        request.setValue(tag, forHTTPHeaderField: "If-None-Match")
        if let direct {
            let picture = try await direct.send(request)
            return picture.file.isEmpty ? nil : picture
        }
        let wire = pictures ?? open()   // pictures follow each other closely, so they share a connection
        pictures = wire
        do {
            let picture = try await answer(to: request, on: wire)
            return picture.file.isEmpty ? nil : picture
        } catch {
            close(wire)
            pictures = nil
            throw error
        }
    }

    /// Scrolls the Mac's active window at once, down if positive. Asked only once, or a slow answer would make it scroll twice.
    func scroll(_ view: String, by pixels: Int) async throws {
        _ = try await post("scroll", json(["id": Int(UInt32.random(in: 1 ... .max)), "by": pixels]), headers: ["X-Live": view], within: 3)
    }

    /// Follows the Mac's state, now and after every change, until the connection ends. `onSign` is called for every sign of life.
    func events(onSign: @escaping () -> Void, show: @escaping (MacState) -> Void) async throws {
        try await prepare()
        var request = ask("events", within: Self.silence)
        request.setValue("1", forHTTPHeaderField: "X-Agent-Alerts")
        if let direct {
            _ = try await direct.send(request) { reply in
                while !Task.isCancelled {
                    let line = try await reply.until(Data([10]), limit: 1 << 20)
                    onSign()
                    if line.starts(with: "data:".utf8) { show(try JSONDecoder().decode(MacState.self, from: line.dropFirst(5))) }
                }
            }
            return
        }
        try await once { wire in
            try await wire.whileConnecting {
                let (bytes, response) = try await wire.session.bytes(for: request)
                wire.signs.isConnected.store(true, ordering: .relaxed)
                if !response.isFine {
                    var body = Data()
                    for try await byte in bytes { body.append(byte) }
                    try response.explain(body)
                }
                for try await line in bytes.lines {
                    onSign()
                    if line.hasPrefix("data:") { show(try JSONDecoder().decode(MacState.self, from: Data(line.dropFirst(5).utf8))) }
                }
            }
        }
    }

    /// The alerts that wait on the Mac, for a short look while the app is closed. None if the Mac doesn't answer.
    func news() async -> [CompletionAlert] {
        let (states, found) = AsyncStream.makeStream(of: MacState.self)
        let look = Task {
            try? await events(onSign: {}, show: { found.yield($0) })
            found.finish()
        }
        defer { look.cancel() }
        for await state in states { return state.agentAlerts }
        return []
    }

    /// Ends every connection, because they may have died unnoticed.
    func hangUp() { retryDirectAt = 0; primary?.close(); wires.forEach { $0.session.invalidateAndCancel() } }

    // MARK: Connections

    private func ask(_ path: String, within left: TimeInterval) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(address)/v1/\(path)")!, timeoutInterval: max(left, 1))
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func post(_ path: String, _ body: Data = Data(), type: String = "application/json", headers: [String: String] = [:], within left: TimeInterval = patience) async throws -> Data {
        try await prepare()
        var request = ask(path, within: min(left, Self.patience))
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in headers.merging(["X-Aurafall": "1", "Content-Type": type], uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: name) }
        return try await once { try await answer(to: request, on: $0).file }
    }

    private func answer(to request: URLRequest, on wire: Wire) async throws -> Picture {
        if let direct { return try await direct.send(request) }
        return try await wire.whileConnecting {
            let (body, response) = try await wire.session.data(for: request)
            if !response.isFine { try response.explain(body) }
            return Picture(tag: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag"), file: body)
        }
    }

    /// Always a new connection: a kept one may have died with the last network, and finding that out takes longer than a handshake.
    private func once<T>(_ use: (Wire) async throws -> T) async throws -> T {
        let wire = open()
        defer { close(wire) }
        return try await use(wire)
    }

    private func open() -> Wire {
        let wire = Wire(isSecure: address.hasPrefix("https:"))
        wires.append(wire)
        return wire
    }

    private func close(_ wire: Wire) {
        wires.removeAll { $0 === wire }
        wire.session.invalidateAndCancel()
    }
}

nonisolated private extension URLResponse {
    var status: Int { (self as? HTTPURLResponse)?.statusCode ?? 0 }
    var isFine: Bool { 200 ..< 300 ~= status }

    /// Only the Mac gives a reason; without one this is Tailscale's answer.
    func explain(_ body: Data) throws -> Never {
        try explainResponse(status, body)
    }
}

nonisolated func explainResponse(_ status: Int, _ body: Data) throws -> Never {
    struct Problem: Decodable { var error: String }
    guard let why = try? JSONDecoder().decode(Problem.self, from: body).error, !why.isEmpty else { throw NotReady() }
    if status >= 500 || status == 408 { throw NotReady(why: why) }
    throw Refused(status: status, message: why)
}

/// A connection that soon notices when nobody is there.
private final class Wire {
    private static let patience = Duration.seconds(8)
    let signs: Signs
    let session: URLSession

    init(isSecure: Bool) {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.httpAdditionalHeaders = ["Accept-Encoding": "identity"]
        signs = Signs(isConnected: !isSecure)   // without encryption there is no sign of it, but that's only for tests
        session = URLSession(configuration: settings, delegate: signs, delegateQueue: nil)
    }

    /// An answer may take a while, but not the connection.
    func whileConnecting<T>(_ use: () async throws -> T) async throws -> T {
        let watch = Task {
            try await Task.sleep(for: Self.patience)
            if !signs.isConnected.load(ordering: .relaxed) { session.invalidateAndCancel() }
        }
        defer { watch.cancel() }
        do { return try await use() } catch {
            try Task.checkCancellation()   // hanging up because of a cancellation isn't a network problem
            throw error
        }
    }
}

/// Follows no redirects, which could carry the token elsewhere.
nonisolated private final class Signs: NSObject, URLSessionDataDelegate {
    let isConnected: Atomic<Bool>

    init(isConnected: Bool) { self.isConnected = Atomic(isConnected) }

    func urlSession(_: URLSession, didReceive _: URLAuthenticationChallenge, completionHandler answer: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        isConnected.store(true, ordering: .relaxed)
        answer(.performDefaultHandling, nil)
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didSendBodyData _: Int64, totalBytesSent _: Int64, totalBytesExpectedToSend _: Int64) {
        isConnected.store(true, ordering: .relaxed)
    }

    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest, completionHandler follow: @escaping (URLRequest?) -> Void
    ) { follow(nil) }
}

extension Mac {
    /// Acknowledge both arrival and decoding so the Mac can pace the video.
    func film(_ view: String, frame: @escaping (Data) throws -> Void) async throws -> String {
        try await prepare()
        guard let direct else { throw URLError(.unsupportedURL) }
        var request = ask("screen/video", within: Self.silence)
        request.setValue(view, forHTTPHeaderField: "X-Live")
        var reason = ""
        _ = try await direct.send(request) { input in
            while !Task.isCancelled {
                let kind = try await input.take(1)[0]
                if kind == 2 { continue }
                let size = try await input.take(4).reduce(0) { $0 << 8 | Int($1) }
                if kind == 0 && size <= 4096 {
                    reason = String(decoding: try await input.take(size), as: UTF8.self)
                    return
                }
                guard kind == 1, size <= 16 << 20 else { throw URLError(.badServerResponse) }
                let number = try await input.take(4)
                _ = try await input.take(7) // dimensions, latency, and refinement flag
                let bytes = try await input.take(size)
                try await input.report(1, number)
                try frame(bytes)
                try await input.report(2, number)
            }
        }
        return reason
    }
}

extension Mac {
    /// Uncompressed 24 kHz mono chunks, followed by text for the phone to read if synthesis failed.
    func speechParts(_ id: String, from offset: Int, says: @escaping (String) -> Void = { _ in }, play: @escaping (Data) throws -> Void) async throws -> String {
        try await prepare()
        var request = ask("speech/\(id)/parts", within: 15)
        request.setValue(String(offset), forHTTPHeaderField: "X-From")
        request.setValue("1", forHTTPHeaderField: "X-Says")
        func read(_ take: (Int) async throws -> Data) async throws -> String {
            while true {
                let header = try await take(5)
                let size = header.dropFirst().reduce(0) { $0 << 8 | Int($1) }
                guard size <= 1 << 20 else { throw URLError(.badServerResponse) }
                let data = try await take(size)
                if header[0] == 0 { return String(decoding: data, as: UTF8.self) }
                if header[0] == 3 {   // the words of the sound that comes next
                    says(String(decoding: data, as: UTF8.self))
                    continue
                }
                guard header[0] == 1, size > 0, size.isMultiple(of: 2) else { throw URLError(.badServerResponse) }
                try play(data)
            }
        }
        if let direct {
            var remaining = ""
            _ = try await direct.send(request) { input in remaining = try await read(input.take) }
            return remaining
        }
        return try await once { wire in
            try await wire.whileConnecting {
                let (bytes, response) = try await wire.session.bytes(for: request)
                guard response.isFine else { throw URLError(.badServerResponse) }
                var cursor = bytes.makeAsyncIterator()
                return try await read { size in
                    var data = Data(capacity: size)
                    while data.count < size {
                        guard let byte = try await cursor.next() else { throw URLError(.networkConnectionLost) }
                        data.append(byte)
                    }
                    return data
                }
            }
        }
    }
}
