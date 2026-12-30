import Foundation
import Network
import Synchronization

/// A small web server on this computer that answers the way a test says.
nonisolated final class Server: Sendable {
    struct Request {
        var path: String
        var headers: [String: String]   // names in lower case
        var body = Data()
        var connection: Int
    }

    enum Answer {
        case reply(Int, String = "", headers: [String: String] = [:])
        /// Sends the text and ends the connection.
        case raw(String)
        case hangUp
        case silence
    }

    private let listener: NWListener
    private let seen = Mutex<[Request]>([])
    private let connections = Mutex<[NWConnection]>([])
    var requests: [Request] { seen.withLock(\.self) }
    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }

    /// `answer` gets every request with its number, starting at 1.
    init(_ answer: @escaping @Sendable (Request, Int) -> Answer) async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let number = connections.withLock { $0.append(connection); return $0.count }
            connection.start(queue: .global())
            Task { await self.serve(connection, number, answer) }
        }
        await withCheckedContinuation { isReady in
            listener.stateUpdateHandler = { if case .ready = $0 { isReady.resume() } }
            listener.start(queue: .global())
        }
    }

    deinit {
        listener.cancel()
        connections.withLock { $0.forEach { $0.cancel() } }
    }

    private func serve(_ connection: NWConnection, _ number: Int, _ answer: (Request, Int) -> Answer) async {
        var received = Data()
        while true {
            while received.range(of: Data("\r\n\r\n".utf8)) == nil {
                guard let more = await Self.read(connection) else { return }
                received += more
            }
            let end = received.range(of: Data("\r\n\r\n".utf8))!
            let lines = String(decoding: received[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let headers = Dictionary(lines.dropFirst().map { line in
                let parts = line.split(separator: ":", maxSplits: 1)
                return (parts[0].lowercased(), parts[1].trimmingCharacters(in: .whitespaces))
            }) { $1 }
            received = Data(received[end.upperBound...])
            let length = Int(headers["content-length"] ?? "") ?? 0
            while received.count < length {
                guard let more = await Self.read(connection) else { return }
                received += more
            }
            let request = Request(path: String(lines[0].split(separator: " ")[1]), headers: headers, body: received.prefix(length), connection: number)
            received = Data(received.dropFirst(length))
            let count = seen.withLock { $0.append(request); return $0.count }
            switch answer(request, count) {
            case .reply(let status, let body, let extra):
                let head = ["HTTP/1.1 \(status) -"] + (status == 204 ? [] : ["Content-Length: \(body.utf8.count)"]) + extra.map { "\($0): \($1)" }
                connection.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8), completion: .idempotent)
            case .raw(let text): return connection.send(content: Data(text.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            case .hangUp: return connection.cancel()
            case .silence: return
            }
        }
    }

    private static func read(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { done in connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in done.resume(returning: data) } }
    }
}
