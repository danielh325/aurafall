import ActivityKit
import Foundation

/// One activity for the entire voice session. Never deliver a queued update to a later session.
final class Island {
    private nonisolated(unsafe) var activity: Activity<TalkActivity>?
    private var monitor: Task<Void, Never>?
    private var previous: TalkActivity.ContentState?
    private var stale = false
    private var updatedAt = uptime()
    var onDismiss: () -> Void = {}
    private let (contents, coming) = AsyncStream<(String, ActivityContent<TalkActivity.ContentState>)>.makeStream(bufferingPolicy: .bufferingNewest(1))

    init() {
        Task {
            for old in Activity<TalkActivity>.activities where old.id != activity?.id { await old.end(nil, dismissalPolicy: .immediate) }
            for await (id, content) in contents where activity?.id == id {
                await activity?.update(content)
            }
        }
    }

    var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    @discardableResult func appear(_ state: TalkActivity.ContentState) -> Bool {
        if let old = activity?.activityState, old != .dismissed, old != .ended {
            show(state)
            return true
        }
        guard isAllowed, let current = try? Activity.request(attributes: TalkActivity(), content: Self.content(state)) else { return false }
        activity = current
        updatedAt = uptime()
        previous = state
        stale = false
        monitor?.cancel()
        let id = current.id
        monitor = Task { [weak self] in
            for await status in current.activityStateUpdates {
                guard !Task.isCancelled, self?.activity?.id == id else { return }
                if status == .dismissed || status == .ended {
                    self?.activity = nil
                    self?.onDismiss()
                    return
                }
            }
        }
        return true
    }

    func show(_ state: TalkActivity.ContentState?, isLast: Bool = false) {
        guard let id = activity?.id else { return }
        guard let state else {
            monitor?.cancel()
            activity = nil
            Task { await Self.end(id) }
            return
        }
        guard state != previous || stale != isLast else { return }
        updatedAt = uptime()
        previous = state
        stale = isLast
        coming.yield((id, Self.content(state, isLast: isLast)))
    }

    @concurrent nonisolated private static func end(_ id: String) async {
        for old in Activity<TalkActivity>.activities where old.id == id {
            await old.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Refresh only from real microphone progress so a suspended app eventually appears stale.
    func refreshIfNeeded(_ state: TalkActivity.ContentState?) {
        guard let state, uptime() - updatedAt >= Phone.patience / 2 else { return }
        previous = nil
        show(state)
    }

    private static func content(_ state: TalkActivity.ContentState, isLast: Bool = false) -> ActivityContent<TalkActivity.ContentState> {
        .init(state: state, staleDate: isLast ? .now : .now + Phone.patience)
    }
}
