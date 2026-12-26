import Foundation

/// Makes Aurafall's phone server reachable at this Mac's own Tailscale address, with HTTPS, and only from the user's own Tailscale network.
@MainActor
final class Tailscale {
    enum State: Equatable {
        case checking, notInstalled, signedOut, off, needsApproval
        /// HTTPS has to be allowed once for the user's Tailscale network, on this page.
        case needsHTTPS(URL)
        case taken          // the address already leads to something else, which isn't ours to replace
        case failed(String)
        case ready
    }
    struct Output { let status: Int32?, out: String, err: String }   // no status: it was still waiting for something

    /// Runs Tailscale's command line tool; nil if it isn't installed. Tests put a pretend one here.
    var run: ([String]) async -> Output? = Tailscale.runTool
    private(set) var host: String?
    private static let target = "http://127.0.0.1:\(PhoneServer.port)"
    private static let dnsPage = URL(string: "https://login.tailscale.com/admin/dns")!

    /// Brings the address up if nothing stands in the way, or says what does.
    func connect() async -> State {
        guard let status = await run(["status", "--json"]) else { return .notInstalled }
        guard let json = Self.object(status.out), let backend = json["BackendState"] as? String else {
            NSLog("Aurafall phone: Tailscale isn't running: \(status.err)")
            return .off
        }
        switch backend {
        case "Running": break
        case "NeedsLogin": return .signedOut
        case "NeedsMachineAuth": return .needsApproval
        case "Starting": return .checking
        default: return .off
        }
        let name = ((json["Self"] as? [String: Any])?["DNSName"] as? String ?? "").lowercased()
        host = name.isEmpty ? nil : name.hasSuffix(".") ? String(name.dropLast()) : name
        let hasHTTPS = (json["CertDomains"] as? [String])?.isEmpty == false
        if !hasHTTPS, let askedAt, Date().timeIntervalSince(askedAt.at) < Self.askAgainAfter { return .needsHTTPS(askedAt.page) }

        switch await port443() {
        case .taken: return .taken
        case .unknown(let why): return .failed(why)
        case .ours: if hasHTTPS, host != nil { return .ready }
        case .free: break
        }
        guard let serve = await run(["serve", "--bg", "--https=443", Self.target]) else { return .notInstalled }
        if hasHTTPS, host != nil, await port443() == .ours { return .ready }
        guard let page = Self.page(in: serve.out + "\n" + serve.err) ?? (hasHTTPS ? nil : Self.dnsPage) else {
            return .failed(Self.lastLine(serve.err) ?? "Tailscale couldn't share this Mac's address.")
        }
        askedAt = (page, Date())
        return .needsHTTPS(page)
    }

    /// Takes the address down again, but only what Aurafall itself put there.
    func disconnect() async {
        guard await port443() == .ours, let off = await run(["serve", "--https=443", "off"]) else { return }
        if off.status != 0 { NSLog("Aurafall phone: Tailscale kept the address: \(off.err)") }
    }

    /// Forgets that HTTPS was asked for, so the next look asks Tailscale afresh.
    func askAgain() { askedAt = nil }
    private var askedAt: (page: URL, at: Date)?
    private static let askAgainAfter: TimeInterval = 10 * 60   // the page for this is only good for a while

    enum Port443: Equatable { case free, ours, taken, unknown(String) }

    private func port443() async -> Port443 {
        guard let output = await run(["serve", "status", "--json"]) else { return .unknown("Tailscale isn't installed.") }
        guard output.status == 0 else { return .unknown(Self.lastLine(output.err) ?? "Tailscale didn't answer.") }
        return Self.port443(in: output.out)
    }

    /// Who has port 443 in what `tailscale serve status --json` prints (an ipn.ServeConfig). Anything unclear counts as taken.
    static func port443(in text: String) -> Port443 {
        guard let config = object(text) else { return text.trimmingCharacters(in: .whitespacesAndNewlines) == "null" ? .free : .taken }
        let web = (config["Web"] as? [String: Any] ?? [:]).filter { $0.key.hasSuffix(":443") }
        let temporary = (config["Foreground"] as? [String: Any] ?? [:]).values.contains { port443(in: $0) != .free }
        if temporary { return .taken }
        guard (config["TCP"] as? [String: Any])?["443"] != nil || !web.isEmpty else { return .free }
        let handlers = web.values.map { ($0 as? [String: Any])?["Handlers"] as? [String: [String: Any]] ?? [:] }
        return handlers.count == 1 && handlers[0].count == 1 && handlers[0]["/"]?["Proxy"] as? String == target ? .ours : .taken
    }
    private static func port443(in config: Any) -> Port443 {
        guard let data = try? JSONSerialization.data(withJSONObject: config) else { return .taken }
        return port443(in: String(decoding: data, as: UTF8.self))
    }

    private static func object(_ text: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }
    private static func lastLine(_ text: String) -> String? { text.split(separator: "\n").last.map { String($0.prefix(200)) } }

    /// The page Tailscale asks the user to visit. Only ever one of Tailscale's own.
    static func page(in text: String) -> URL? {
        text.split(whereSeparator: \.isWhitespace).lazy.compactMap { URL(string: String($0)) }
            .first { $0.scheme == "https" && ($0.host() == "tailscale.com" || $0.host()?.hasSuffix(".tailscale.com") == true) }
    }

    // MARK: The real tool

    private static let places = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
    private static let patience: TimeInterval = 15

    /// `serve` prints a link and then waits for the user to visit it, so it is ended as soon as there is a link, or after a while.
    static func runTool(_ arguments: [String]) async -> Output? {
        guard let path = places.first(where: FileManager.default.isExecutableFile) else { return nil }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = Agent.cliEnvironment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }   // the app itself is the tool, and would open its window otherwise
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        var printed = Data(), problems = Data()
        Agent.follow(out) { printed.append($0) }
        Agent.follow(err) { problems.append($0) }
        do { try p.run() } catch { return Output(status: -1, out: "", err: error.localizedDescription) }
        await AppControl.waitUntil(patience) { !p.isRunning || (arguments.first == "serve" && page(in: String(decoding: printed, as: UTF8.self)) != nil) }
        let isWaiting = p.isRunning
        if isWaiting { p.terminate() }
        await AppControl.waitUntil(1) { out.fileHandleForReading.readabilityHandler == nil && err.fileHandleForReading.readabilityHandler == nil }   // the rest of what it printed
        return Output(status: isWaiting ? nil : p.terminationStatus, out: String(decoding: printed, as: UTF8.self), err: String(decoding: problems, as: UTF8.self))
    }
}
