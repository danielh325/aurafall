import AppKit
import IrohLib
import Network

/// Brings phones here without Tailscale: by iroh, which finds a way between two devices that know each other's keys. Everything is encrypted from one to the
/// other. Where there is no direct way, one of iroh's public relays passes it on. That can't read it, but sees addresses, times and amounts.
@MainActor
final class DirectLink: ObservableObject {
    enum State: Equatable { case off, connecting, ready, failed(String) }
    enum Way: Equatable { case direct, relay }

    nonisolated static let protocolName = Data("aurafall-phone/1".utf8)
    /// A phone that isn't paired gets this long, for one request, which has to be the code from the screen.
    private static let strangerSeconds = 15.0, maxStrangers = 8
    private static let key = Keychain("direct link", account: "this Mac")

    @Published private(set) var state = State.off
    /// How the phones that are connected now get here, by their keys.
    @Published private(set) var ways: [String: Way] = [:]
    /// Tests stay on this Mac and keep their key to themselves.
    var isLocal = false
    var secret: () throws -> Data = DirectLink.storedKey

    /// Whether a phone with this key is paired.
    var knows: (String) -> Bool = { _ in false }
    var serve: (PhoneWire, String) async -> Void = { wire, _ in wire.close() }

    private var endpoint: Endpoint?, accepting: Task<Void, Never>?, minding: Task<Void, Never>?
    private var network: NWPathMonitor?, isOnline = true, waking: NSObjectProtocol?
    private static let aloneFor: TimeInterval = 25
    private var open: [(device: String, connection: Connection)] = [], strangers = 0

    /// This Mac's address for phones. It holds for as long as the key does.
    var ticket: String? {
        guard state == .ready, let endpoint else { return nil }
        return try? "\(EndpointTicket.fromAddr(addr: endpoint.addr()))"
    }

    func start() async {
        guard endpoint == nil, state != .connecting else { return }
        state = .connecting
        do {
            let key = try secret()
            let options = isLocal ? EndpointOptions(preset: presetMinimal(), secretKey: key, alpns: [Self.protocolName], relayMode: .disabled())
                : EndpointOptions(preset: presetN0(), secretKey: key, alpns: [Self.protocolName])
            let new = try await Endpoint.bind(options: options)
            guard state == .connecting else { return try await new.close() }   // turned off meanwhile
            endpoint = new
            accepting = Task { [weak self] in
                while let incoming = await new.acceptNext() { self?.accept(incoming) }
            }
            if isLocal { state = .ready } else { mind() }
        } catch {
            NSLog("Aurafall phone: no direct link: \(error)")
            state = .failed((error as? ToolError)?.message ?? (error as? IrohError)?.message() ?? error.localizedDescription)
        }
    }

    /// Sees that a relay always knows this Mac, so that phones find it. After sleep, on another Wi-Fi or after a while without internet, iroh doesn't always
    /// find its way back by itself; then it starts afresh, with the same key.
    private func mind() {
        guard minding == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in Task { @MainActor [weak self] in await self?.networkChanged(path.status == .satisfied) } }
        monitor.start(queue: .main)
        network = monitor
        waking = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor [weak self] in await self?.networkChanged(true) }
        }
        minding = Task {
            var known = Date()
            while !Task.isCancelled {
                let isKnown = endpoint?.homeRelayStatus().contains(where: \.isConnected) == true
                if endpoint != nil, isKnown != (state == .ready) { state = isKnown ? .ready : .connecting }
                if isKnown || !open.isEmpty || !isOnline { known = Date() }
                if Date().timeIntervalSince(known) > Self.aloneFor {
                    known = Date()
                    NSLog("Aurafall phone: no relay for a while, so the direct link starts afresh")
                    await renew()
                }
                try? await Task.sleep(for: .seconds(isKnown ? 5 : 0.5))
            }
        }
    }

    private func networkChanged(_ isOnline: Bool) async {
        self.isOnline = isOnline
        await endpoint?.networkChange()
    }

    func renew() async {
        guard let old = endpoint else { return }
        accepting?.cancel()
        open.forEach { Self.close($0.connection) }
        (endpoint, state) = (nil, .off)
        try? await old.close()
        await start()
    }

    func stop() async {
        state = .off
        minding?.cancel()
        network?.cancel()
        waking.map(NSWorkspace.shared.notificationCenter.removeObserver)
        (minding, network, waking) = (nil, nil, nil)
        accepting?.cancel()
        (accepting, ways) = (nil, [:])
        open.forEach { Self.close($0.connection) }
        open = []
        let old = endpoint
        endpoint = nil
        try? await old?.close()
    }

    /// A phone was removed. If it asked for that itself, the answer still has to get there; anything else it asks for meanwhile is refused.
    func drop(_ device: String) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            if !knows(device) { open.filter { $0.device == device }.forEach { Self.close($0.connection) } }
        }
    }

    private func accept(_ incoming: Incoming) {
        Task {
            guard let connection = try? await incoming.accept().connect() else { return }
            let device = connection.remoteId().description
            if !knows(device) {
                await meet(connection, device)
                guard knows(device) else { return Self.close(connection) }   // it had the code, so it can stay
            }
            open.append((device, connection))
            let watching = Task {   // the way there changes as the phone moves about
                while !Task.isCancelled {
                    let now: Way = connection.paths().first(where: \.isSelected)?.isRelay == false ? .direct : .relay
                    if ways[device] != now { ways[device] = now }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            while let stream = try? await connection.acceptBi() {
                guard knows(device) else { await serve(StreamWire(stream), device); break }   // it hears that it was removed
                Task { await serve(StreamWire(stream), device) }
            }
            watching.cancel()
            Self.close(connection)
            open.removeAll { $0.connection === connection }
            if !open.contains(where: { $0.device == device }) { ways[device] = nil }
        }
    }

    private func meet(_ connection: Connection, _ device: String) async {
        guard strangers < Self.maxStrangers else { return }
        strangers += 1
        defer { strangers -= 1 }
        let limit = Task { try await Task.sleep(for: .seconds(Self.strangerSeconds)); Self.close(connection) }
        if let stream = try? await connection.acceptBi() { await serve(StreamWire(stream), device) }
        limit.cancel()
    }

    private static func close(_ connection: Connection) { try? connection.close(errorCode: 0, reason: Data()) }

    /// The same every time, as it is what phones know this Mac by. On a locked Mac nobody could answer macOS if it had a question about it.
    private static func storedKey() throws -> Data {
        if let known = try key.read(mayAsk: !Voice.isScreenLocked()).flatMap({ Data(base64Encoded: $0) }), known.count == 32 { return known }
        let new = SecretKey.generate().toBytes()
        try key.save(new.base64EncodedString())
        return new
    }
}

/// One request of a phone that is connected directly.
@MainActor
private final class StreamWire: PhoneWire {
    private let stream: BiStream
    private var isFinished = false
    init(_ stream: BiStream) { self.stream = stream }

    func receive() async -> Data? {
        guard let data = try? await stream.recv().read(sizeLimit: 1 << 16), !data.isEmpty else { return nil }
        return data
    }

    func send(_ data: Data, isLast: Bool, isAnswer: Bool) async {
        do {
            if !data.isEmpty { try await stream.send().writeAll(buf: data) }
            if isLast {
                isFinished = true
                try await stream.send().finish()
            }
        } catch { close() }
    }

    func stepBack() async { try? await stream.send().setPriority(p: -1) }

    func close() {
        let (stream, isFinished) = (stream, isFinished)
        Task {
            try? await stream.recv().stop(errorCode: 0)
            if !isFinished { try? await stream.send().reset(errorCode: 0) }   // what was finished still has to arrive
        }
    }
}
