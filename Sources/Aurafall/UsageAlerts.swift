import Foundation
import os

/// Tells the user when the limits of their ChatGPT or Claude plan start afresh. Both say themselves when that is, so nothing is opened or asked for it:
/// Codex writes it into its files, and Claude sends it along with every answer to Jarvis.
@MainActor
final class UsageAlerts {
    static let shared = UsageAlerts()

    enum Service: String, Codable { case chatGPT = "ChatGPT", claude = "Claude" }
    enum Span: String, Codable { case hours, week }
    /// `used` in percent.
    struct Reading: Equatable { var service: Service, span: Span, used: Double, resets: Date, at: Date }
    struct Window: Codable, Equatable { var service: Service, span: Span, used: Double, resets: Date, at: Date, isTold = false }

    /// Someone who hardly used it doesn't wait for more.
    static let worthTelling = 50.0
    /// The two sides round the same moment differently.
    private static let sameWindow: TimeInterval = 10 * 60, grace: TimeInterval = 60
    /// Older news, as after a Mac that was off, is none.
    private static let fresh: TimeInterval = 24 * 3600
    private static let every: Duration = .seconds(300), key = "usageWindows"
    private static let log = Logger(subsystem: "local.jarvis.app", category: "usage")

    private(set) var windows: [Window]
    private let defaults: UserDefaults
    private var loop: Task<Void, Never>?
    var now: () -> Date = { Date() }
    var announce: (Service, Span) -> Void = { UsageAlerts.announce($0, $1) }

    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
        windows = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Window].self, from: $0) } ?? []
    }

    func applySetting() {
        loop?.cancel()
        loop = !AppSettings.shared.usageAlerts ? nil : Task { [weak self] in
            while !Task.isCancelled {
                let usage = await Task.detached(priority: .utility) { ConditionCheck.usage() }.value
                if Task.isCancelled { return }
                self?.saw(usage)
                self?.look()
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    func saw(_ usage: ConditionCheck.Usage?) {
        guard let usage else { return }
        saw(Reading(service: .chatGPT, span: .hours, used: usage.short.used, resets: usage.short.resets, at: usage.at))
        if let long = usage.long { saw(Reading(service: .chatGPT, span: .week, used: long.used, resets: long.resets, at: usage.at)) }
    }

    /// A `rate_limit_event` of Claude Code. It has more for some plans, which nobody needs here.
    static func readings(_ event: [String: Any], at: Date) -> [Reading] {
        let windows = (event["rate_limit_info"] as? [String: Any])?["unifiedWindows"] as? [String: Any] ?? [:]
        return [("five_hour", Span.hours), ("seven_day", .week)].compactMap { name, span in
            guard let one = windows[name] as? [String: Any], let share = one["utilization"] as? Double, let resets = one["resetsAt"] as? Double else { return nil }
            return Reading(service: .claude, span: span, used: share * 100, resets: Date(timeIntervalSince1970: resets), at: at)
        }
    }

    func saw(_ reading: Reading) {
        guard let i = windows.firstIndex(where: { $0.service == reading.service && $0.span == reading.span }) else {
            windows.append(Window(service: reading.service, span: reading.span, used: reading.used, resets: reading.resets, at: reading.at))
            return save()
        }
        guard reading.at > windows[i].at else { return }
        // A new window has begun, perhaps earlier than was said.
        if reading.resets > windows[i].resets + Self.sameWindow {
            if !windows[i].isTold { tell(windows[i], endedAt: min(reading.at, windows[i].resets)) }
            windows[i] = Window(service: reading.service, span: reading.span, used: reading.used, resets: reading.resets, at: reading.at)
        } else { (windows[i].used, windows[i].at) = (max(windows[i].used, reading.used), reading.at) }
        save()
    }

    /// Whether the time of one is up.
    func look() {
        for i in windows.indices where !windows[i].isTold && now() >= windows[i].resets + Self.grace {
            windows[i].isTold = true
            tell(windows[i], endedAt: windows[i].resets)
        }
        save()
    }

    private func tell(_ window: Window, endedAt end: Date) {
        // With the week used up, five new hours are of no use.
        let isBlocked = window.span == .hours && windows.contains { $0.service == window.service && $0.span == .week && $0.used >= 99 && $0.resets > now() }
        let isNews = window.used >= Self.worthTelling && now().timeIntervalSince(end) < Self.fresh && !isBlocked
        Self.log.notice("\(window.service.rawValue, privacy: .public) \(window.span.rawValue, privacy: .public) has reset, used \(Int(window.used)) percent, told \(isNews)")
        if isNews { announce(window.service, window.span) }
    }

    private func save() { if let data = try? JSONEncoder().encode(windows) { defaults.set(data, forKey: Self.key) } }

    nonisolated static func text(_ service: Service, _ span: Span, inChinese: Bool) -> String {
        let name = service == .chatGPT ? (inChinese ? "ChatGPT 和 Codex" : "ChatGPT and Codex") : "Claude"
        return switch span {
        case .hours: inChinese ? "你的 \(name) 用量已重置。" : "Your \(name) usage has reset."
        case .week: inChinese ? "你的 \(name) 每周用量已重置。" : "Your weekly \(name) usage has reset."
        }
    }
    private static func announce(_ service: Service, _ span: Span) {
        let language = TaskScheduler.shared.language
        AgentJobs.shared.queue(AgentAlert(text: text(service, span, inChinese: language.isChinese), language: language), for: ChatScan.shared.listener())
    }
}
