import ActivityKit
import Foundation

/// Keeps what the Lock Screen and the Dynamic Island show up to date. iOS wants something there for as long as an app records without being open.
final class Island {
    private nonisolated(unsafe) var activity: Activity<TalkActivity>?   // can be used from anywhere, only its type doesn't say so
    private var updatedAt = uptime()
    private let (contents, coming) = AsyncStream<ActivityContent<TalkActivity.ContentState>?>.makeStream(bufferingPolicy: .bufferingNewest(1))

    init() {
        Task {
            for old in Activity<TalkActivity>.activities where old.id != activity?.id { await old.end(nil, dismissalPolicy: .immediate) }   // from before iOS closed the app
            for await content in contents {
                if let content { await activity?.update(content) } else {
                    nonisolated(unsafe) let ended = activity
                    activity = nil
                    await ended?.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Only possible while the app is open, or for someone who pressed a button elsewhere.
    func appear(_ state: TalkActivity.ContentState) {
        if let old = activity?.activityState, old != .dismissed, old != .ended { return }   // people can swipe it away
        activity = try? Activity.request(attributes: TalkActivity(), content: Self.content(state))
    }

    /// Nil takes it away. `isLast`: the app is about to be stopped, so what is shown here is out of date from now on.
    func show(_ state: TalkActivity.ContentState?, isLast: Bool = false) {
        updatedAt = uptime()
        coming.yield(state.map { Self.content($0, for: isLast ? 0 : Phone.patience) })
    }

    /// Quiet standby can outlast the stale date. Refresh from actual microphone
    /// progress, without waking the app on a timer or recreating a dismissed card.
    func refreshIfNeeded(_ state: TalkActivity.ContentState?) {
        if let state, uptime() - updatedAt >= Phone.patience / 2 { show(state) }
    }

    private static func content(_ state: TalkActivity.ContentState, for time: TimeInterval = Phone.patience) -> ActivityContent<TalkActivity.ContentState> { .init(state: state, staleDate: .now + time) }
}
