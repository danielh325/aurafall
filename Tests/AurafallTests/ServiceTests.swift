import Foundation
import Testing
@testable import Aurafall

@Test func servicesNeedEncryptionOrThisMac() {
    #expect(Service(address: " https://api.deepseek.com/anthropic ", model: "deepseek-flash")?.isLocal == false)
    #expect(Service(address: "http://localhost:11434", model: "qwen3.5")?.isLocal == true)
    for address in ["http://api.deepseek.com/anthropic", "http://localhost.example.com", "file:///etc/passwd", "api.deepseek.com", ""] {
        #expect(Service(address: address, model: "m") == nil, "\(address)")
    }
    #expect(Service(address: "https://api.deepseek.com", model: " ") == nil)
}

@Test func aServiceNeverGetsTheClaudeSignIn() throws {
    let mine = ["PATH": "/bin", "ANTHROPIC_API_KEY": "sk-ant-mine", "ANTHROPIC_CUSTOM_HEADERS": "x: y", "CLAUDE_CODE_OAUTH_TOKEN": "mine", "CLAUDE_CODE_USE_BEDROCK": "1"]
    let service = try #require(Service(address: "https://api.deepseek.com/anthropic", model: "deepseek-flash"))
    #expect(service.environment(from: mine, key: "theirs") == [
        "PATH": "/bin", "ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic", "ANTHROPIC_AUTH_TOKEN": "theirs",
        "ANTHROPIC_DEFAULT_SONNET_MODEL": "deepseek-flash", "ANTHROPIC_DEFAULT_OPUS_MODEL": "deepseek-flash", "ANTHROPIC_DEFAULT_HAIKU_MODEL": "deepseek-flash",
    ])
    // Without a token of its own, Claude Code would send the user's.
    #expect(service.environment(from: mine, key: nil)["ANTHROPIC_AUTH_TOKEN"]?.isEmpty == false)
}

@Test func presetsAreUsable() {
    for provider in Provider.allCases {
        guard let preset = provider.preset else { continue }
        #expect(Service(address: preset.address, model: preset.model) != nil, "\(provider)")
        #expect(URL(string: preset.keyPage)?.scheme == "https")
    }
}

@MainActor @Test func openRouterUsesTheModelFromItsMenu() throws {
    let settings = AppSettings.shared, before = (settings.providerRaw, settings.openRouterModel)
    defer { (settings.providerRaw, settings.openRouterModel) = before }
    let models = Provider.openRouterModels
    #expect(Set(models.map(\.id)).count == models.count && Set(models.map(\.name)).count == models.count)
    (settings.providerRaw, settings.openRouterModel) = ("OpenRouter", models[3].id)
    let service = try #require(settings.service)
    #expect(service.url.absoluteString == "https://openrouter.ai/api" && service.model == models[3].id)
    // A key saved while it was still under Other is found.
    #expect(service.keyAccount == "https://openrouter.ai/api" && service.legacyKey?.account == "openrouter.ai")
    settings.providerRaw = "DeepSeek"
    #expect(settings.service?.model == Provider.deepseek.preset?.model)
}

@Test func serviceKeysAreScopedToTheEndpoint() throws {
    let addresses = ["http://localhost:8080/a", "http://localhost:8081/a", "http://localhost:8080/b", "https://localhost:8080/a"]
    let accounts = try addresses.map { address in try #require(Service(address: address, model: "m")).keyAccount }
    #expect(Set(accounts).count == addresses.count)
    let preset = try #require(Provider.deepseek.preset)
    #expect(Service(address: preset.address, model: "m")?.keyAccount == "api.deepseek.com")
    #expect(Service(address: preset.address + "/other", model: "m")?.keyAccount != "api.deepseek.com")
    #expect(Service(address: "http://[::1]:11434", model: "m")?.isLocal == true)
    for address in ["https://user:pass@example.org", "https://example.org/?key=x", "https://example.org/#fragment"] {
        #expect(Service(address: address, model: "m") == nil)
    }
}

@MainActor @Test func legacyServiceKeysMoveOnlyToTheChosenAddress() throws {
    let host = UUID().uuidString.lowercased() + ".invalid"
    let first = try #require(Service(address: "https://\(host)/one", model: "m"))
    let second = try #require(Service(address: "https://\(host)/two", model: "m"))
    let old = try #require(first.legacyKey)
    defer { try? old.save(""); try? first.save(key: ""); try? second.save(key: "") }
    try old.save("legacy")
    #expect(!first.hasKey && !second.hasKey)
    try second.save(key: "existing")
    #expect(throws: (any Error).self) { try old.move(to: second.keyAccount) }
    #expect(old.exists && second.key == "existing")
    try old.move(to: first.keyAccount)
    #expect(!old.exists && first.key == "legacy" && second.key == "existing")
}
