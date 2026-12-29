import Foundation

/// A date or a time for a field of a form, which has a part of its own for every number.
struct TypedDate: Equatable {
    /// What goes into the parts from left to right, such as "3", "15", "2027", "10", "30" and "A".
    let parts: [String]
    /// The same numbers as browsers write them, with hours up to 23.
    private let numbers: [Int]
    /// The day as browsers write it, if the order is beyond doubt, which it isn't in "3/5/2027".
    private let day: String?

    /// nil if it can't be told what goes where, as with words or a year of two digits.
    init?(_ text: String, in locale: Locale = Self.region()) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if (1...4).contains(text.count), text.allSatisfy({ $0.isASCII && $0.isNumber }) {   // for the part that has the cursor
            (parts, numbers, day) = ([text], [], nil)
            return
        }
        guard let all = text.wholeMatch(of: #/(?:([0-9]{1,4})([\/.\-])([0-9]{1,2})\2([0-9]{1,4})|([0-9]{8}))?[\s,T]*(?:([0-9]{1,2})[:.]?([0-9]{2})?(?::00)?\s*(?:([AaPp])\.?[Mm]\.?)?)?/#)?.output else { return nil }
        var date = [all.1, all.3, all.4].compactMap { $0.map(String.init) }, whole: String?
        if let eight = all.5 {
            let isYearFirst = (1900...2099).contains(Int(eight.prefix(4)) ?? 0) && (1...12).contains(Int(eight.dropFirst(4).prefix(2)) ?? 0) && (1...31).contains(Int(eight.suffix(2)) ?? 0)
            var rest = eight
            date = (isYearFirst ? [4, 2, 2] : [2, 2, 4]).map { count in
                defer { rest = rest.dropFirst(count) }
                return String(rest.prefix(count))
            }
        }
        if !date.isEmpty {
            switch (date[0].count, date[2].count) {
            case (4, 1...2):   // fields show 2027-03-15 as the region has it, so it goes in like that
                whole = zip([4, 2, 2], date).map { String(repeating: "0", count: $0 - $1.count) + $1 }.joined(separator: "-")
                let named = Dictionary(uniqueKeysWithValues: zip("yMd", date))
                date = Self.order(in: locale).compactMap { named[$0] }
            case (1...2, 4): break   // as it is, in the order the field shows
            default: return nil
            }
        }
        var time: [String] = [], clock: [Int] = []
        if let given = all.6.flatMap({ Int($0) }) {
            let half = all.8?.uppercased(), minutes = all.7.map(String.init) ?? "00"
            guard all.7 != nil || half != nil, half == nil ? given < 24 : (1...12).contains(given), let minute = Int(minutes), minute < 60 else { return nil }   // a number alone could be anything
            let hour = half == nil ? given : given % 12 + (half == "P" ? 12 : 0)
            clock = [hour, minute]
            time = Self.has24Hours(in: locale) ? [String(hour), minutes] : [String((hour + 11) % 12 + 1), minutes, hour < 12 ? "A" : "P"]
        }
        guard !date.isEmpty || !time.isEmpty else { return nil }
        (parts, numbers, day) = (date + time, date.compactMap { Int($0) } + clock, whole)
    }

    /// Whether a field that says "2027-03-15T14:30" has it.
    func isShown(in value: String) -> Bool {
        if let day, !value.hasPrefix(day) { return false }
        var shown = value.split { !$0.isNumber }.compactMap { Int($0) }
        for number in numbers {
            guard let i = shown.firstIndex(of: number) else { return false }
            shown.remove(at: i)
        }
        return shown.allSatisfy { $0 == 0 }   // seconds
    }

    /// The Mac's region, by which browsers go. `Locale.current` has only the languages this app has.
    static func region(_ settings: UserDefaults = .standard) -> Locale {
        guard let id = settings.string(forKey: "AppleLocale") else { return .current }
        var region = Locale.Components(identifier: id)
        // The switch for 24-hour time in System Settings
        if settings.bool(forKey: "AppleICUForce24HourTime") { region.hourCycle = .zeroToTwentyThree }
        if settings.bool(forKey: "AppleICUForce12HourTime") { region.hourCycle = .oneToTwelve }
        return Locale(components: region)
    }
    /// "Mdy" in the United States, "dMy" in most countries, "yMd" in China.
    private static func order(in locale: Locale) -> [Character] {
        let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "M/d/y"
        return "yMd".sorted { (format.firstIndex(of: $0) ?? format.endIndex) < (format.firstIndex(of: $1) ?? format.endIndex) }
    }
    private static func has24Hours(in locale: Locale) -> Bool {
        DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains { "Hk".contains($0) } == true
    }
}
