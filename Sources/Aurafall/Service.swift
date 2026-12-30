import Foundation

/// Who answers. It is always Claude Code that runs; the others take the same requests as Anthropic, at their own address.
enum Provider: String, CaseIterable, Identifiable {
    case claude = "Claude", deepseek = "DeepSeek", kimi = "Kimi", openRouter = "OpenRouter", other = "Other"
    var id: String { rawValue }

    /// Only models that take pictures inside tool results, which is how they get to see the screen.
    var preset: (address: String, model: String, keyPage: String)? {
        switch self {
        case .deepseek: ("https://api.deepseek.com/anthropic", "deepseek-flash", "https://platform.deepseek.com/api_keys")
        case .kimi: ("https://api.moonshot.ai/anthropic", "kimi-k3.1-pro", "https://platform.kimi.ai")
        case .openRouter: ("https://openrouter.ai/api", Self.openRouterModels[0].id, "https://openrouter.ai/settings/keys")
        case .claude, .other: nil
        }
    }

    /// Models that see pictures and use tools. Those with a ~ are always the newest of their kind; any other goes in under Other, with the same address.
    static let openRouterModels: [(id: String, name: String)] = [
        ("~anthropic/claude-sonnet-latest", "Claude Sonnet"), ("~anthropic/claude-opus-latest", "Claude Opus"),
        ("~openai/gpt-sol-latest", "GPT Sol"), ("~openai/gpt-terra-latest", "GPT Terra"), ("~openai/gpt-luna-latest", "GPT Luna"),
        ("~google/gemini-pro-latest", "Gemini Pro"), ("~google/gemini-flash-latest", "Gemini Flash"),
        ("~x-ai/grok-latest", "Grok"), ("~z-ai/glm-latest", "GLM"), ("~moonshotai/kimi-latest", "Kimi"),
        ("qwen/qwen4-max", "Qwen 4 Max"), ("minimax/minimax-m4", "MiniMax M4"), ("mistralai/mistral-large-4-0", "Mistral Large 4"),
    ]

    /// What the user has to have for it.
    var needs: String {
        switch self {
        case .claude: "With your Claude plan. No API key."
        case .deepseek, .kimi: "With an API key. You pay \(rawValue) for what you use."
        case .openRouter: "GPT, Gemini, Grok and more with one API key. You pay OpenRouter for what you use."
        case .other: "Another service that works like Anthropic's, or a model on this Mac."
        }
    }
}

/// An AI service used instead of Claude.
struct Service: Equatable {
    let url: URL, model: String

    /// The key and pictures of the screen go there, so it has to be encrypted or on this Mac.
    init?(address: String, model: String) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host(), !host.isEmpty, !model.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && Self.isThisMac(host)) else { return nil }
        (self.url, self.model) = (url, model)
    }

    var isLocal: Bool { Self.isThisMac(url.host() ?? "") }
    private static func isThisMac(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) }

    /// What Claude Code needs to use this service. Nothing of the user's Claude or Anthropic sign-in may go along:
    /// a key is always set, even for a service that needs none, as Claude Code would otherwise send its own.
    func environment(from base: [String: String], key: String?) -> [String: String] {
        base.filter { !$0.key.hasPrefix("ANTHROPIC_") && !$0.key.hasPrefix("CLAUDE_CODE_USE_") && $0.key != "CLAUDE_CODE_OAUTH_TOKEN" }.merging([
            "ANTHROPIC_BASE_URL": url.absoluteString,
            "ANTHROPIC_AUTH_TOKEN": key ?? "none",
            "ANTHROPIC_DEFAULT_SONNET_MODEL": model, "ANTHROPIC_DEFAULT_OPUS_MODEL": model, "ANTHROPIC_DEFAULT_HAIKU_MODEL": model,
        ]) { $1 }
    }

    // MARK: The key, in the Keychain

    /// One for each address, so a key never goes to a service it isn't for.
    var keyAccount: String {
        // Only the exact built-in endpoints can reuse their original host-based accounts.
        if Self.keptByHost.contains(where: { $0.preset?.address == url.absoluteString }), let host = url.host() { return host }
        return url.absoluteString
    }
    /// Not OpenRouter: those who had it under Other have its key under the full address.
    private static let keptByHost: [Provider] = [.deepseek, .kimi]

    private var keychain: Keychain { Keychain("service", account: keyAccount) }
    var hasKey: Bool { keychain.exists }

    // Older custom services stored only a host. Never choose a destination for that key implicitly.
    var legacyKey: Keychain? {
        guard let host = url.host(), host != keyAccount,
              !Self.keptByHost.contains(where: { $0.preset.flatMap { URL(string: $0.address)?.host() } == host }) else { return nil }
        return Keychain("service", account: host)
    }

    var key: String? {
        do { return try keychain.read(mayAsk: UnlockHardware.isLocked() == false) } catch {
            NSLog("Aurafall: couldn't read the key for \(url.host() ?? ""): \(error)")
            return nil
        }
    }

    /// An empty key removes the one there is.
    func save(key: String) throws { try keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
}

extension AppSettings {
    var provider: Provider { Provider(rawValue: providerRaw) ?? .claude }

    /// Nil for Claude, and while the address or model of another service is missing or not allowed.
    var service: Service? {
        if provider == .claude { return nil }
        return Service(address: provider.preset?.address ?? serviceAddress, model: provider == .openRouter ? openRouterModel : provider.preset?.model ?? serviceModel)
    }

    /// The environment for every `claude` Aurafall starts. Never falls back to Claude when another service was chosen.
    /// `inProject`: it codes in a folder and should know the rules there. All others go without (`Agent.withoutProjectRules`).
    func claudeEnvironment(inProject: Bool = false) throws -> [String: String] {
        guard !mustChooseAI else { throw ToolError.failed(Self.noServiceChosen) }
        let base = inProject ? Agent.cliEnvironment : Agent.cliEnvironment.merging(Agent.withoutProjectRules) { $1 }
        guard provider != .claude else { return base }
        guard let service else { throw ToolError.failed(Self.serviceIncomplete) }
        let key = service.key
        guard key != nil || service.isLocal else { throw ToolError.failed(Self.serviceIncomplete) }
        return service.environment(from: base, key: key)
    }

    nonisolated static let noServiceChosen = "Choose an AI first. The window for it is on your Mac."
    nonisolated static let engineMissing = "Claude Code isn't installed on your Mac. It runs every AI you can choose. You can install it from the window on your Mac."
    nonisolated static let serviceIncomplete = "The AI service you chose isn't set up yet. Add its key in Settings › General on your Mac."
    nonisolated static let serviceUnreachable = "I can't reach the AI service you chose. Check your internet connection, then ask again."
}
