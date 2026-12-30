import CryptoKit
import Foundation

/// The Mac's settings on a phone, to look at. The Mac describes the pages and the phone only draws them, so what is added here needs no new app there.
@MainActor
final class PhoneControls {
    static let shared = PhoneControls()
    typealias JSON = [String: Any]

    let scheduler: TaskScheduler, shortcuts: TaskShortcuts, away: Away
    var settings: AppSettings { .shared }

    init(scheduler: TaskScheduler? = nil, shortcuts: TaskShortcuts? = nil, away: Away? = nil) {
        (self.scheduler, self.shortcuts, self.away) = (scheduler ?? .shared, shortcuts ?? .shared, away ?? .shared)
    }

    // MARK: Asking

    private var seq = Int(Date().timeIntervalSince1970 * 1000)   // keeps rising when the app is opened again
    nonisolated static let waits: TimeInterval = 20
    private static let looksEvery: Duration = .milliseconds(500)

    /// What was sent last in each language, and its tag.
    private var last: [Language: (stamp: String, tag: String)] = [:]

    /// All pages, and a tag that is the same as long as they are. Something changed and changed back gets a new one: a phone may have seen what was in between.
    func pages(in language: Language) -> (json: JSON, tag: String) {
        let json: JSON = ["pages": all(Words(isChinese: language.isChinese)), "forms": JSON()], stamp = Self.stamp(json)
        seq += 1
        let tag = last[language].flatMap { $0.stamp == stamp ? $0.tag : nil } ?? "\(stamp)-\(seq)"
        last[language] = (stamp, tag)
        return (json.merging(["seq": seq, "tag": tag]) { $1 }, tag)
    }

    /// The pages once they differ from those the phone has; nil if nothing changes for a while.
    func next(after tag: String?, in language: Language, for time: TimeInterval = PhoneControls.waits, isGone: () -> Bool = { false }) async -> JSON? {
        let end = Date() + time
        while true {
            let now = pages(in: language)
            if now.tag != tag { return now.json }
            guard Date() < end, !isGone(), !Task.isCancelled else { return nil }
            try? await Task.sleep(for: Self.looksEvery)
        }
    }

    // MARK: Small things

    /// The same for the same content, whenever it is made.
    static func stamp(_ json: JSON) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return "" }
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Texts in the phone's language.
    struct Words {
        let isChinese: Bool
        func callAsFunction(_ english: String, _ chinese: String) -> String { isChinese ? chinese : english }
        func time(_ minutes: Int) -> String { StayAwakeRequest.spoken(minutes, inChinese: isChinese) }
        func clock(_ date: Date) -> String { ScheduledTask.clock(date, inChinese: isChinese) }
    }
}
