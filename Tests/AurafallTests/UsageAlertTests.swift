import Foundation
import Testing
@testable import Aurafall

@MainActor @Test func aResetIsToldOnceAndOnlyIfItWasNeeded() throws {
    let defaults = try #require(UserDefaults(suiteName: "usage-\(UUID())")), start = Date(timeIntervalSince1970: 1_800_000_000)
    var clock = start, told: [String] = []
    func make() -> UsageAlerts {
        let alerts = UsageAlerts(defaults: defaults)
        (alerts.now, alerts.announce) = ({ clock }, { told.append("\($0.rawValue) \($1.rawValue)") })
        return alerts
    }
    func reading(_ used: Double, _ hours: Double, _ span: UsageAlerts.Span = .hours, _ service: UsageAlerts.Service = .chatGPT) -> UsageAlerts.Reading { .init(service: service, span: span, used: used, resets: start + hours * 3600, at: clock) }
    var alerts = make()
    alerts.saw(reading(61, 2)); clock += 60; alerts.saw(reading(83, 2)); alerts.look()
    #expect(told.isEmpty)
    alerts = make()   // the app was opened again meanwhile
    clock = start + 2 * 3600 + 30; alerts.look()
    #expect(told.isEmpty)
    clock += 60; alerts.look(); alerts.look()
    #expect(told == ["ChatGPT hours"])
    // The next window begins with the next use. That isn't told again.
    clock += 600; alerts.saw(reading(3, 7.2)); alerts.look()
    clock = start + 8 * 3600; alerts.look()
    #expect(told.count == 1)   // 3 percent: nobody was waiting

    // One that began earlier than was said, and one while the week is used up.
    clock += 60; alerts.saw(reading(90, 12, .hours, .claude)); clock += 60; alerts.saw(reading(2, 14, .hours, .claude))
    #expect(told == ["ChatGPT hours", "Claude hours"])
    clock += 60; alerts.saw(reading(100, 80, .week)); alerts.saw(reading(70, 13)); clock = start + 13.5 * 3600; alerts.look()
    #expect(told.count == 2)
    clock = start + 81 * 3600; alerts.look()
    #expect(told.last == "ChatGPT week" && told.count == 3)
    // After a Mac that was off for days it is no news.
    alerts.saw(reading(95, 85)); clock = start + 200 * 3600; alerts.look()
    #expect(told.count == 3)

    // As Claude Code really sends it.
    let event = try #require(try JSONSerialization.jsonObject(with: Data(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1798507800,"unifiedWindows":{"five_hour":{"utilization":0.83,"resetsAt":1798507800},"seven_day":{"utilization":0.1,"resetsAt":1799100000}}}}"#.utf8)) as? [String: Any])
    let seen = UsageAlerts.readings(event, at: clock)
    #expect(seen.map(\.span) == [.hours, .week] && seen.map { Int($0.used.rounded()) } == [83, 10] && seen[0].resets == Date(timeIntervalSince1970: 1_798_507_800))
    #expect(UsageAlerts.readings([:], at: clock).isEmpty)
    #expect(UsageAlerts.text(.claude, .hours, inChinese: false) == "Your Claude usage has reset.")
}
