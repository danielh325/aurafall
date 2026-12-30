import Foundation
import IrohLib

/// One authenticated iroh connection, with an independent bidirectional stream per request.
final class Direct {
    static func newKey() -> Data { SecretKey.generate().toBytes() }

    private let ticket: String, key: Data, local: Bool
    private var endpoint: Endpoint?
    private var connecting: Task<Connection, Error>?
    private var connection: Connection?
    private var generation = 0

    init(ticket: String, key: Data, local: Bool = false) { self.ticket = ticket; self.key = key; self.local = local }

    func close() {
        generation += 1
        connecting?.cancel()
        connecting = nil
        try? connection?.close(errorCode: 0, reason: Data())
        connection = nil
        if let endpoint { Task { try? await endpoint.close() } }
        endpoint = nil
    }

    func prepare() async throws { _ = try await connect() }

    private func connect() async throws -> Connection {
        if let connection, connection.closeReason() == nil { return connection }
        if let connecting { return try await connecting.value }
        let epoch = generation
        let task = Task {
            let remote = try EndpointTicket.fromString(str: ticket).endpointAddr()
            if endpoint == nil {
                let options = local ? EndpointOptions(preset: presetMinimal(), secretKey: key, relayMode: .disabled())
                    : EndpointOptions(preset: presetN0(), secretKey: key)
                let new = try await Endpoint.bind(options: options)
                if Task.isCancelled { try? await new.close(); throw CancellationError() }
                endpoint = new
            }
            guard let endpoint else { throw CancellationError() }
            return try await endpoint.connect(addr: remote, alpn: Data("aurafall-phone/1".utf8))
        }
        connecting = task
        let timeout = Task { try await Task.sleep(for: .seconds(12)); task.cancel() }
        defer {
            timeout.cancel()
            if epoch == generation { connecting = nil }
        }
        do {
            let opened = try await task.value
            guard epoch == generation else { throw CancellationError() }
            connection = opened
            return opened
        } catch {
            if epoch == generation { close() }
            throw error
        }
    }

    func send(_ request: URLRequest, consume: ((DirectReply) async throws -> Void)? = nil) async throws -> Picture {
        let link = try await connect()
        try Task.checkCancellation()
        let stream: BiStream
        do { stream = try await link.openBi() }
        catch {
            if connection === link && !Task.isCancelled { close() }
            throw error
        }
        let reply = DirectReply(stream)
        defer { reply.close() }
        let timeout = Task {
            while true {
                try await Task.sleep(for: .seconds(request.timeoutInterval))
                if uptime() - reply.lastRead >= request.timeoutInterval {
                    reply.close()
                    if connection === link && request.timeoutInterval >= 10 { close() }
                    return
                }
            }
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            let data = request.httpBody ?? Data()
            var head = "\(request.httpMethod ?? "GET") \(request.url!.path) HTTP/1.1\r\n"
            for (key, value) in request.allHTTPHeaderFields ?? [:] { head += "\(key): \(value)\r\n" }
            try await stream.send().writeAll(buf: Data((head + "Content-Length: \(data.count)\r\n\r\n").utf8) + data)
            let header = try await reply.until(Data("\r\n\r\n".utf8), limit: 16384)
            let lines = String(decoding: header, as: UTF8.self).components(separatedBy: "\r\n")
            guard let code = lines.first?.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { throw URLError(.badServerResponse) }
            var fields = [String: String]()
            for line in lines.dropFirst() {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2 { fields[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
            }
            if (200..<300).contains(code), let consume {
                try await consume(reply)
                return Picture(file: Data())
            }
            let body = try await reply.take(Int(fields["content-length"] ?? "") ?? 0)
            if !(200..<300).contains(code) { try explainResponse(code, body) }
            return Picture(tag: fields["etag"], file: body)
        } onCancel: { Task { @MainActor in reply.close() } }
    }
}

final class DirectReply {
    private let stream: BiStream
    private var buffer = Data()
    private var closed = false
    private(set) var lastRead = uptime()
    init(_ stream: BiStream) { self.stream = stream }

    func close() {
        guard !closed else { return }
        closed = true
        Task { [stream] in
            try? await stream.recv().stop(errorCode: 0)
            try? await stream.send().finish()
        }
    }

    func report(_ kind: UInt8, _ number: Data) async throws {
        try await stream.send().writeAll(buf: Data([kind]) + number)
    }

    private func more() async throws {
        try Task.checkCancellation()
        let bytes = try await stream.recv().read(sizeLimit: 65536)
        guard !bytes.isEmpty else { throw URLError(.networkConnectionLost) }
        lastRead = uptime()
        buffer.append(bytes)
    }

    func take(_ count: Int) async throws -> Data {
        guard (0...32_000_000).contains(count) else { throw URLError(.badServerResponse) }
        while buffer.count < count { try await more() }
        defer { buffer.removeFirst(count) }
        return Data(buffer.prefix(count))
    }

    func until(_ delimiter: Data, limit: Int) async throws -> Data {
        while true {
            if let range = buffer.range(of: delimiter) {
                guard range.lowerBound - buffer.startIndex <= limit else { throw URLError(.badServerResponse) }
                defer { buffer.removeSubrange(buffer.startIndex..<range.upperBound) }
                return Data(buffer[..<range.lowerBound])
            }
            guard buffer.count <= limit else { throw URLError(.badServerResponse) }
            try await more()
        }
    }
}
