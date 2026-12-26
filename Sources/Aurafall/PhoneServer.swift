import Foundation
import Network

struct PhoneAnswer {
    var status = 200, type = "application/json", body = Data(), headers: [String: String] = [:]

    static func json(_ value: [String: Any]) -> PhoneAnswer {
        do { return PhoneAnswer(body: try JSONSerialization.data(withJSONObject: value)) } catch { return .error(500, "Something went wrong on your Mac.") }
    }
    /// `why` is a sentence for the user.
    static func error(_ status: Int, _ why: String) -> PhoneAnswer {
        var answer = json(["error": why])
        answer.status = status
        return answer
    }
    static let done = PhoneAnswer(status: 204)

    /// Everything before the body. An event stream has no length, as it only ends when one side leaves.
    fileprivate func head(isStream: Bool = false) -> Data {
        // API answers are private, so no cache may keep them; the web app's files replace this.
        let all = ["Connection": "close", "Content-Type": type, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                   "Cross-Origin-Resource-Policy": "same-origin"].merging(isStream || status == 204 ? [:] : ["Content-Length": "\(body.count)"]) { $1 }.merging(headers) { $1 }
        return Data(("HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\n" + all.map { "\($0): \($1)\r\n" }.sorted().joined() + "\r\n").utf8)
    }
}

/// One connection carries one request, or one stream of events.
@MainActor
final class PhoneConnection {
    var phone: UUID?
    var isSending: Bool { sending > 0 }
    private var sending = 0
    private let conn: NWConnection
    private var closing: Task<Void, Never>?

    init(_ conn: NWConnection) {
        self.conn = conn
        conn.start(queue: .main)
    }

    /// Ends the connection if it is still there after this long; each new deadline replaces the last one.
    func close(after seconds: TimeInterval?) {
        closing?.cancel()
        closing = seconds.map { seconds in Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { close() } } }
    }
    func close() { closing?.cancel(); conn.cancel() }

    /// nil once the other side has finished or gone.
    func receive() async -> Data? {
        await withCheckedContinuation { c in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in c.resume(returning: data?.isEmpty == false ? data : nil) }
        }
    }

    func send(_ data: Data, isLast: Bool = false) async {
        sending += 1
        await withCheckedContinuation { c in
            conn.send(content: data, contentContext: isLast ? .finalMessage : .defaultMessage, isComplete: isLast, completion: .contentProcessed { _ in c.resume() })
        }
        sending -= 1
    }

    /// Answers, then lets the other side finish: closing while it still sends would throw the answer away.
    func finish(_ answer: PhoneAnswer, linger: TimeInterval) async {
        await send(answer.head() + answer.body, isLast: true)
        close(after: linger)
        while await receive() != nil {}
        close()
    }

    /// Stays until the phone leaves or is thrown out.
    func stream(begin: () -> Void) async {
        close(after: nil)
        await send(PhoneAnswer(type: "text/event-stream").head(isStream: true))
        begin()
        _ = await receive()   // it has nothing more to say, so this is the end
        close()
    }
}

/// HTTP on 127.0.0.1 only, where `tailscale serve` hands over what arrives for this Mac. Knows about sizes, deadlines and connections; what is allowed and what
/// it means is up to `PhoneLink`.
@MainActor
final class PhoneServer {
    static let port: UInt16 = 47615
    static let headLimit = 16 << 10, maxConnections = 64
    /// Seconds for the headers, the body (a minute of speech over a slow network), the answer, and for the other side to take it.
    struct Deadlines { var head = 10.0, body = 110.0, answer = 120.0, linger = 2.0 }

    var deadlines = Deadlines()   // tests are less patient
    private(set) var port: UInt16 = 0
    private var listener: NWListener?
    private var connections: [PhoneConnection] = []

    /// Called before any of the body is read. Returns a refusal, or how large the body may be.
    var admit: (HTTPRequest, PhoneConnection) -> Result<Int, PhoneRefusal> = { _, _ in .success(0) }
    /// nil if the connection was used for something else.
    var answer: (HTTPRequest, PhoneConnection) async -> PhoneAnswer? = { _, _ in nil }

    var isRunning: Bool { listener != nil }
    var connectionCount: Int { connections.count }

    func start(port wanted: UInt16) async throws {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let params = NWParameters(tls: nil, tcp: options)
        params.allowLocalEndpointReuse = true   // or a restarted Aurafall would have to wait for its old connections to expire
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wanted) ?? .any)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { conn in MainActor.assumeIsolated { self.accept(conn) } }
        let failure: NWError? = await withCheckedContinuation { c in
            var isDecided = false   // only touched on the main queue
            listener.stateUpdateHandler = { state in
                guard !isDecided else { return }
                switch state {
                case .ready: isDecided = true; c.resume(returning: nil)
                case .failed(let error), .waiting(let error): isDecided = true; c.resume(returning: error)
                default: break
                }
            }
            listener.start(queue: .main)
        }
        if let failure { listener.cancel(); throw failure }
        self.listener = listener
        port = listener.port?.rawValue ?? wanted
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.forEach { $0.close() }
    }

    /// Ends everything a phone still has open.
    func drop(_ phone: UUID) { connections.filter { $0.phone == phone }.forEach { $0.close() } }

    private func accept(_ conn: NWConnection) {
        guard listener != nil, connections.count < Self.maxConnections else { return conn.cancel() }
        let connection = PhoneConnection(conn)
        connections.append(connection)
        Task {
            await serve(connection)
            connection.close()
            connections.removeAll { $0 === connection }
        }
    }

    private func serve(_ connection: PhoneConnection) async {
        connection.close(after: deadlines.head)
        var data = Data(), head: (request: HTTPRequest, end: Data.Index)?
        while head == nil {
            guard let more = await connection.receive() else { return }
            data.append(more)
            head = HTTPRequest.head(data)
            if data.count > Self.headLimit, (head?.end ?? .max) > Self.headLimit { return await refuse(connection, .error(431, "That request is too large.")) }
            if head == nil, data.range(of: HTTPRequest.headEnd) != nil { return await refuse(connection, .error(400, AppName.put(in: "That isn't a request Aurafall understands."))) }
        }
        guard var (request, start) = head else { return }
        guard request.headers["transfer-encoding"] == nil else { return await refuse(connection, .error(411, "That request doesn't say how long it is.")) }
        let sent = request.headers["content-length"] ?? "0"
        guard sent.allSatisfy(\.isASCII), sent.allSatisfy(\.isNumber), let length = Int(sent) else { return await refuse(connection, .error(400, AppName.put(in: "That isn't a request Aurafall understands."))) }
        switch admit(request, connection) {
        case .failure(let refusal): return await refuse(connection, refusal.answer)
        case .success(let limit): guard length <= limit else { return await refuse(connection, .error(413, "That is too long.")) }
        }
        connection.close(after: deadlines.body)
        while data.count - start < length {
            guard let more = await connection.receive() else { return }
            data.append(more)
        }
        request.body = Data(data[start..<start + length])
        connection.close(after: deadlines.answer)
        guard let answer = await answer(request, connection) else { return }
        await connection.finish(answer, linger: deadlines.linger)
    }

    private func refuse(_ connection: PhoneConnection, _ answer: PhoneAnswer) async { await connection.finish(answer, linger: deadlines.linger) }
}

struct PhoneRefusal: Error { let answer: PhoneAnswer }

/// The web app: these files and no others, from the app's bundle, or from the repo for `swift run` and tests.
@MainActor
enum PhoneApp {
    private static let types = ["index.html": "text/html; charset=utf-8", "style.css": "text/css; charset=utf-8", "manifest.webmanifest": "application/manifest+json",
                                "app.js": "text/javascript", "link.js": "text/javascript", "sound.js": "text/javascript", "recorder.js": "text/javascript", "sw.js": "text/javascript",
                                "halo.webp": "image/webp", "cursor.webp": "image/webp", "icon-180.png": "image/png", "icon-192.png": "image/png", "icon-512.png": "image/png"]
    private static let folder = Bundle.main.url(forResource: "Phone", withExtension: nil)
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Phone").standardizedFileURL
    private static let policy = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; media-src blob:; connect-src 'self'; manifest-src 'self'; "
        + "worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

    static func has(_ path: String) -> Bool { types[name(path)] != nil }

    static func file(_ path: String) -> PhoneAnswer {
        guard let type = types[name(path)] else { return .error(404, "There is nothing here.") }
        do {
            var body = try Data(contentsOf: folder.appendingPathComponent(name(path)))
            if AppName.isRenamed, !type.hasPrefix("image/") {   // the page, and the link to the phone app, are this copy's
                body = Data(AppName.put(in: String(decoding: body, as: UTF8.self)).replacingOccurrences(of: "aurafall://", with: AppName.scheme + "://").utf8)
            }
            return PhoneAnswer(type: type, body: body,
                               headers: ["Cache-Control": "no-cache", "Content-Security-Policy": policy, "Permissions-Policy": "microphone=(self), camera=(), geolocation=()",
                                         "Cross-Origin-Opener-Policy": "same-origin"])
        } catch {
            NSLog("Aurafall phone: \(path) is missing: \(error)")
            return .error(500, "Part of the phone app is missing. Install Aurafall again on your Mac.")
        }
    }

    private static func name(_ path: String) -> String { path == "/" ? "index.html" : String(path.dropFirst()) }
}
