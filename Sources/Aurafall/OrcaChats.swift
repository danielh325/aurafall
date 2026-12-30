import Foundation

/// Sends through Orca's local chat CLI and follows the receipt for that exact message.
@MainActor
final class OrcaChats {
    static let shared = OrcaChats()
    private static let retryDelay: Duration = .seconds(5)
    private static let timeToTrack: Duration = .seconds(6 * 3600)

    struct Chat: Decodable {
        let orcaSessionId: UUID?
        let kind: String
        let agent: String
        let workspace: String?
        let repo: String?   // none in a folder that isn't a project
        let title: String?
        let state: String
        var address: String { "orca_session_id:" + (orcaSessionId?.uuidString.lowercased() ?? "") }
        /// How to say where it is: "Jarvis main".
        var place: String { Self.spokenPlace(repo: repo ?? "", workspace: workspace ?? "") }
        static let longestPlace = 28
        static func spokenPlace(repo: String, workspace: String) -> String {
            let place = repo.isEmpty || workspace.localizedCaseInsensitiveContains(repo) ? workspace : "\(repo) \(workspace)"
            return AgentAlert.brief(place, limit: longestPlace)
        }
        var displayAgent: String { agent == "codex" ? "Codex" : agent.capitalized }
    }

    /// What `agent send` prints: the receipt sits inside the result.
    struct Sent: Decodable {
        struct Receipt: Decodable { let requestId: UUID }
        let receipt: Receipt
    }
    struct Check: Decodable {
        let status: String
        let outcome: String?
        let reason: String?
        var blockedOn: String? = nil
        var attention: AgentAlert.Attention? {
            guard status == "timed_out" else { return nil }
            switch blockedOn {
            case "question": return .question
            case "permission": return .approval
            default: return nil
            }
        }
        var terminal: AgentAlert.Outcome? {
            switch status {
            case "timed_out": return nil
            case "done":
                switch outcome {
                case "success": return .finished
                case "failure": return .failed
                case "cancellation": return .cancelled
                default: return .unconfirmed
                }
            case "refused": return .failed
            case "unproven" where reason == "unread": return nil   // Orca was too busy to look; ask again
            default: return .unconfirmed
            }
        }
    }

    struct Response<Value: Decodable>: Decodable {
        struct Problem: Decodable { let message: String? }
        let ok: Bool
        let result: Value?
        let error: Problem?
    }

    private struct Listing: Decodable { let agents: [Chat] }
    private var following: [UUID: (task: Task<Void, Never>, what: AgentAlert.Ongoing, chat: UUID?)] = [:]
    /// Chats whose answer to a message from Jarvis is being followed.
    var followed: Set<UUID> { Set(following.values.compactMap(\.chat)) }
    var ongoing: [AgentAlert.Ongoing] { following.values.map(\.what) }

    func list() async throws -> [Chat] {
        let result: Listing = try await run(["agent", "list"])
        return result.agents.filter { $0.kind == "chat" && $0.orcaSessionId != nil }
    }

    func send(_ text: String, to chat: Chat, title: String, phone: UUID?, language: Language) async throws {
        guard chat.orcaSessionId != nil else { throw ToolError.invalid("Choose an Orca chat first.") }
        let clock = ContinuousClock()
        let started = clock.now
        let sent: Sent = try await run(["agent", "send", "--id", chat.address, "--text", text])
        let receipt = sent.receipt
        guard following[receipt.requestId] == nil else { return }
        let place = AgentAlert.Place.orca(chat.place)
        let task = Task {
            defer { following[receipt.requestId] = nil }
            var outcome: AgentAlert.Outcome = .unconfirmed
            var announced: AgentAlert.Attention?
            while clock.now - started < Self.timeToTrack && !Task.isCancelled {
                do {
                    let check: Check = try await run(["agent", "wait", receipt.requestId.uuidString.lowercased(), "--timeout", "5"])
                    guard !Task.isCancelled else { return }
                    if let ended = check.terminal { outcome = ended; break }
                    if let attention = check.attention, attention != announced {
                        AgentJobs.shared.queue(AgentAlert(agent: chat.displayAgent, place: place, title: title, language: language,
                                                          outcome: .needsInput(attention)), for: phone)
                    }
                    if check.status == "timed_out" { announced = check.attention }
                    if check.status != "timed_out" { try? await Task.sleep(for: Self.retryDelay) }
                } catch {
                    // Reads can be retried after Orca restarts. Never resend the prompt.
                    try? await Task.sleep(for: Self.retryDelay)
                }
            }
            guard !Task.isCancelled else { return }
            let alert = AgentAlert(agent: chat.displayAgent, place: place, title: title, language: language, outcome: outcome)
            AgentJobs.shared.queue(alert, for: phone)
        }
        following[receipt.requestId] = (task, .init(agent: chat.displayAgent, place: place, title: title, phone: phone), chat.orcaSessionId)
    }

    nonisolated static let command = "/Applications/Orca.app/Contents/Resources/bin/orca"
    /// Orca can be stuck. What is only read can be asked for again, but a message gets more time, as nobody could tell afterwards whether it was sent.
    private nonisolated static func patience(_ args: [String]) -> Duration { args.dropFirst().first == "send" ? .seconds(60) : .seconds(20) }

    nonisolated func run<T: Decodable>(_ args: [String], by path: String = OrcaChats.command, within limit: Duration? = nil) async throws -> T {
        guard FileManager.default.isExecutableFile(atPath: path) else { throw ToolError.failed("The local Orca CLI isn't installed.") }
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args + ["--environment", "local", "--json"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let time = limit ?? Self.patience(args), end = Task { try await Task.sleep(for: time); process.terminate() }
        defer { end.cancel() }
        async let stderr = AgentJobs.readAll(errors)
        let raw = await AgentJobs.readAll(output)
        _ = await stderr
        let message = try? JSONDecoder().decode(Response<T>.self, from: Data(raw.utf8))
        guard let message, message.ok, let result = message.result else {
            throw ToolError.failed(message?.error?.message ?? "Jarvis couldn't read Orca's reply. A message may already have been sent, so don't send it again.")
        }
        return result
    }
}
