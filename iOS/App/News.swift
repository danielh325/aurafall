import BackgroundTasks
import UserNotifications

/// How this iPhone tells what has finished on the Mac while the app isn't open.
extension Phone {
    func notify(_ alert: CompletionAlert) async -> Bool {
        let center = UNUserNotificationCenter.current(), content = UNMutableNotificationContent()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
        content.body = String(localized: "A task finished on your Mac. Open Jarvis for details.")
        do { try await center.add(.init(identifier: alert.id.uuidString, content: content, trigger: nil)) } catch { return false }
        return true
    }

    static let newsTask = (Bundle.main.bundleIdentifier ?? "") + ".news"

    /// Asks iOS to start the closed app for a look at what has finished. iOS decides when, and whether at all.
    func planRefresh() async {
        guard mac != nil, await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.newsTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
