import Testing
@testable import Aurafall

extension SharedAgentTests {
    @Test @MainActor func naturalMandarinVoiceCanBeChosenByName() throws {
        let settings = AppSettings.shared, before = settings.mandarinVoiceID
        defer { settings.mandarinVoiceID = before }
        let previousVoice = try #require(NaturalVoice.mandarinVoices.last)
        settings.mandarinVoiceID = previousVoice.id
        let voice = try #require(NaturalVoice.mandarinVoices.first)
        let changes = try SettingsByName.changes(for: ["mandarinVoice": voice.name])
        #expect(changes.count == 1)
        #expect(settings.mandarinVoiceID == previousVoice.id)
        let change = try #require(changes.first)
        #expect(change.key == "mandarinVoice")
        _ = change.change.make()
        #expect(settings.mandarinVoiceID == voice.id)
    }
}
