import Foundation
import Testing
@testable import Aurafall

@MainActor @Test func quietHoursGoOverMidnight() {
    let night = QuietHours(from: 23 * 60, to: 9 * 60)
    for minute in [1380, 1439, 0, 539] { #expect(night.contains(minute)) }
    for minute in [540, 720, 1379] { #expect(!night.contains(minute)) }
    #expect(QuietHours(from: 60, to: 120).contains(60) && !QuietHours(from: 60, to: 120).contains(120) && !QuietHours(from: 600, to: 600).contains(600))
    let settings = AppSettings.shared
    #expect(!settings.quietHours && settings.quietFrom == 1380 && settings.quietTo == 540 && QuietHours.chosen == nil)   // off until somebody wants it
    settings.quietHours = true
    defer { settings.quietHours = false }
    #expect(QuietHours.chosen == night)
    #expect(!QuietHours.isNow())   // or the tests would go otherwise at night
}

@MainActor @Test func aNightOfAlertsIsOneSentence() {
    func chat(_ outcome: AgentAlert.Outcome, _ language: Language = .en) -> (alert: AgentAlert, phone: UUID?) { (AgentAlert(agent: "Claude", place: nil, title: "Trip", language: language, outcome: outcome), nil) }
    let reset = (alert: AgentAlert(text: "Your Claude usage has reset.", language: .en), phone: UUID?.none)
    #expect(AgentJobs.afterQuiet([chat(.finished), chat(.needsInput(.question)), reset]).count == 3)   // two are soon said
    let many = AgentJobs.afterQuiet([chat(.finished), chat(.failed), reset, chat(.needsInput(.approval)), chat(.finished)])
    #expect(many.map(\.alert.text) == ["Your Claude usage has reset.", "During your quiet hours, 3 chats finished and 1 chat needs your input."])
    #expect(AgentJobs.afterQuiet(Array(repeating: chat(.finished, .zh), count: 3)).map(\.alert.text) == ["安静时段里，3 个对话已结束。"])
}

extension SharedAgentTests {
    /// Whoever asks gets an answer at night too. Nothing else makes a sound.
    @MainActor @Test func atNightOnlyAnswersAreHeard() async throws {
        let speaker = Speaker.shared, session = Session.shared, settings = AppSettings.shared, isNow = QuietHours.isNow, volume = Speaker.volume, speaks = settings.speakReplies, chime = session.playChime
        defer { speaker.stop(); (QuietHours.isNow, Speaker.volume, settings.speakReplies, session.playChime, session.micOn, session.reply) = (isNow, volume, speaks, chime, false, nil) }
        var chimes = 0
        (Speaker.volume, settings.speakReplies, session.playChime, PhoneLink.shared.origin, session.phase) = (0, true, { _ in chimes += 1 }, nil, .idle)
        for isQuiet in [true, false] {
            QuietHours.isNow = { isQuiet }
            chimes = 0
            speaker.say("Notes is open.", here: true)
            #expect(speaker.isSpeaking)
            speaker.stop()
            #expect(speaker.answersToItsName == !isQuiet && speaker.fillIn("Okay.", in: .en) == !isQuiet)
            speaker.stop()
            session.micOn = true
            session.micOn = false
            #expect(chimes == (isQuiet ? 0 : 2))
            // What it does is still told, in writing.
            session.finish("open Notes", "Opened Notes.")
            #expect(session.reply == "Opened Notes.")
            speaker.stop()
        }
        // The phone keeps the hours by itself.
        #expect(PhoneLink.shared.state(for: UUID())["quiet"] == nil)
        settings.quietHours = true
        defer { settings.quietHours = false }
        #expect(PhoneLink.shared.state(for: UUID())["quiet"] as? [String: Int] == ["from": 1380, "to": 540])
    }
}
