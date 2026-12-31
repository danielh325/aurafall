import SwiftUI

/// The hours in which nothing makes a sound by itself: no "hi", no "one moment", no chimes and no alerts, which wait. What the user asks for is answered quietly.
struct QuietHours: Equatable {
    /// Minutes since midnight. From 23:00 to 9:00 goes over midnight; the same twice is never.
    var from: Int, to: Int

    func contains(_ minute: Int) -> Bool { from <= to ? (from..<to).contains(minute) : minute >= from || minute < to }
    func contains(_ date: Date, calendar: Calendar = .current) -> Bool { contains(Self.minute(of: date, calendar)) }

    static func minute(of date: Date, _ calendar: Calendar = .current) -> Int { calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date) }
    static let range = 0..<1440
    /// How loud an answer is then.
    static let volume: Float = 0.3

    /// Nil if the user wants none.
    @MainActor static var chosen: QuietHours? { let settings = AppSettings.shared; return settings.quietHours ? QuietHours(from: settings.quietFrom, to: settings.quietTo) : nil }
    /// Tests run at any time of day, and say themselves when it is quiet.
    @MainActor static var isNow: () -> Bool = { Bundle.main.bundleIdentifier != nil && chosen?.contains(Date()) == true }
}

struct QuietHoursSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Quiet hours", isOn: $settings.quietHours)
            if settings.quietHours {
                VStack(alignment: .leading, spacing: 8) {
                    if settings.quietFrom == settings.quietTo {
                        Text("Choose different times to schedule quiet hours.")
                    } else {
                        Label("Quiet hours are shaded below.", systemImage: "moon.fill")
                            .foregroundStyle(.indigo)
                    }
                    QuietSchedule(hours: QuietHours(from: settings.quietFrom, to: settings.quietTo))
                }
                DatePicker("From", selection: time($settings.quietFrom), displayedComponents: .hourAndMinute)
                DatePicker("To", selection: time($settings.quietTo), displayedComponents: .hourAndMinute)
            }
        } header: { Text("Quiet hours") } footer: {
            Hint("Alerts wait then, and there are no sounds. If you ask for something, you get a quiet answer. The phone apps do the same.")
        }
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        let day = Calendar.current.startOfDay(for: Date())
        return Binding { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: day) ?? day } set: { minutes.wrappedValue = QuietHours.minute(of: $0) }
    }
}
