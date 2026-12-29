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
    let id = UUID().uuidString
    private let born = Date.now
    let type: String
    let body: Data
    let confirm: Confirm?
    let lang: Lang
    var isSpoken: Bool { type == "audio/wav" }

    init(spoken samples: [Int16], confirm: Confirm? = nil, lang: Lang = .en) { (type, body, self.confirm, self.lang) = ("audio/wav", wav(samples), confirm, lang) }
    init(typed text: String, lang: Lang = .en) { (type, body, confirm, self.lang) = ("application/json", json(["text": text]), nil, lang) }

    /// How long to try, at most 2 minutes. The Mac only knows for 10 what it has already done, so half a minute before that it's over.
    func timeLeft(at now: Date = .now) -> TimeInterval { min(max(born.addingTimeInterval(570).timeIntervalSince(now), 0), 120) }

    /// How many milliseconds ago the talking ended, so that the Mac knows if it heard the same sentence itself. Nil for what was typed.
    func spokenAgo(at now: Date = .now) -> Int? { isSpoken ? Int(min(max(now.timeIntervalSince(born), 0), 600) * 1_000) : nil }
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

    private let address: String
    private let token: String?
    private var wires: [Wire] = []
    private var pictures: Wire?

    init(_ address: String, token: String? = nil) { (self.address, self.token) = (address, token) }

    /// Returns the token and the Mac's name.
    func pair(code: String, name: String) async throws -> (token: String, name: String?) {
        struct Paired: Decodable {
            var token: String
            var mac: String?
        }
        let paired = try JSONDecoder().decode(Paired.self, from: await post("pair", json(["code": code, "name": name, "platform": "ios"])))
        return (paired.token, paired.mac)
    }

    func say(_ request: Request, within left: TimeInterval) async throws -> Answer {
        var headers = ["X-Request-ID": request.id, "X-Language": request.lang.rawValue]
        headers["X-Spoken-Ago"] = request.spokenAgo().map(String.init)
        return try JSONDecoder().decode(Answer.self, from: await post("say", request.body, type: request.type, headers: headers, within: left))
    }

    func confirm(_ id: String, _ approve: Bool, within left: TimeInterval) async throws { _ = try await post("confirm", json(["id": id, "approve": approve]), within: left) }
    func stop(within left: TimeInterval) async throws { _ = try await post("stop", within: left) }
    func unpair() async throws { _ = try await post("unpair", within: 5) }
    func speech(_ id: String) async throws -> Data { try await once { try await answer(to: ask("speech/\(id)", within: 15), on: $0).file } }

    /// The next picture of the screen that isn't the one tagged `after`, or nil if nothing changes for a while. `view` is the same as long as somebody looks.
    func watch(_ view: String, after tag: String?) async throws -> Picture? {
        var request = ask("screen", within: Self.patience)
        request.setValue(view, forHTTPHeaderField: "X-Live")
        request.setValue(tag, forHTTPHeaderField: "If-None-Match")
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

    /// Follows the Mac's state, now and after every change, until the connection ends. `onSign` is called for every sign of life.
    func events(onSign: () -> Void, show: (MacState) -> Void) async throws {
        try await once { wire in
            try await wire.whileConnecting {
                let (bytes, response) = try await wire.session.bytes(for: ask("events", within: Self.silence))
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

    /// Ends every connection, because they may have died unnoticed.
    func hangUp() { wires.forEach { $0.session.invalidateAndCancel() } }

    // MARK: Connections

    private func ask(_ path: String, within left: TimeInterval) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(address)/v1/\(path)")!, timeoutInterval: max(left, 1))
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func post(_ path: String, _ body: Data = Data(), type: String = "application/json", headers: [String: String] = [:], within left: TimeInterval = patience) async throws -> Data {
        var request = ask(path, within: min(left, Self.patience))
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in headers.merging(["X-Aurafall": "1", "Content-Type": type], uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: name) }
        return try await once { try await answer(to: request, on: $0).file }
    }

    private func answer(to request: URLRequest, on wire: Wire) async throws -> Picture {
        try await wire.whileConnecting {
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
        struct Problem: Decodable { var error: String }
        guard let why = try? JSONDecoder().decode(Problem.self, from: body).error, !why.isEmpty else { throw NotReady() }
        if status >= 500 || status == 408 { throw NotReady(why: why) }
        throw Refused(status: status, message: why)
    }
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
