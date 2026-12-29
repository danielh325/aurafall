import Foundation
import Testing
@testable import Aurafall

/// A screen whose recording takes a while to start, like the real one, and that notes what is asked of it.
private final class SlowScreen: VideoSource, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [String] = []
    var log: [String] { lock.withLock { steps } }
    private func note(_ step: String) { lock.withLock { steps.append(step) } }

    var newest: VideoPicture? { nil }
    func start(_ onNew: @escaping @Sendable () -> Void) async throws {
        note("starting")
        try await Task.sleep(for: .milliseconds(200))
        note("started")
    }
    func stop() async { note("stopped") }
    func check() async throws { note("checked") }
}

@Test func aLiveViewStartsOnlyOneRecording() async {
    let screen = SlowScreen()
    let video = ScreenVideo(screen, noPicture: "No picture", send: { _ in }, receive: { try? await Task.sleep(for: .seconds(60)); return nil })
    await video.run { screen.log.contains("checked") ? "Over" : nil }
    #expect(screen.log == ["starting", "started", "checked", "stopped"])   // checking starts one too if there is none yet
}
