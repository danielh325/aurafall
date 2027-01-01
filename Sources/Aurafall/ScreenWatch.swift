import AppKit
import CryptoKit
import SwiftUI

/// Lets a paired phone follow this Mac's screen. The phone asks for the next picture and gets it once something has changed, so a still screen costs next to nothing.
/// While someone watches, a sign with a Stop button shows it here.
@MainActor
final class ScreenWatch: ObservableObject {
    static let shared = ScreenWatch()
    struct Picture { let tag: String, jpeg: Data, taken: ContinuousClock.Instant }

    /// Seconds between two pictures, how long a phone waits for a change, and how soon somebody who stopped asking has left. (Tests wait less.)
    var every = 0.35, activeEvery = 0.10, patience = 10.0, leavesAfter = 4.0
    /// Takes a picture. Tests replace it.
    var take: () async throws -> Data = {
        try await ScreenCapture.shared.capture(forPhone: true, quality: 0.5).jpeg
    }

    /// The phone that is watching now; the newest if there are several.
    @Published private(set) var watcher: String?
    private var watching: [String: (phone: UUID, until: Date)] = [:]
    /// Views that were ended here. The phone has to open a new one to go on.
    private var ended: Set<String> = []
    private var latest: Picture?
    private var lastChange = ContinuousClock.now - .seconds(60)
    /// Each view's scrolls.
    private var marks: [String: ScrollMarks] = [:]
    private var lastScroll = ContinuousClock.now - .seconds(60)
    // Check frequently during interaction, then back off on a still desktop.
    private var pace: Double {
        let active = ContinuousClock.now - max(lastChange, lastScroll) < .seconds(2)
        return active || Session.shared.isWorking ? min(every, activeEvery) : every
    }
    private var leaving: Task<Void, Never>?, awake: NSObjectProtocol?, sign: NSPanel?

    enum Outcome { case picture(Picture), unchanged, ended }

    /// The next picture that isn't the one the phone has. `view` is the phone's name for this one time of watching.
    func next(after tag: String?, view: String, phone: UUID, name: String, isGone: () -> Bool = { false }) async throws -> Outcome {
        let end = Date() + patience
        repeat {
            guard !ended.contains(view) else { return .ended }
            stay(view, phone, name)
            let picture: Picture
            do { picture = try await self.picture() }
            catch where ended.contains(view) { return .ended }
            if ended.contains(view) { return .ended }
            if picture.taken < lastScroll { continue }   // somebody has scrolled meanwhile, so it is out of date
            if picture.tag != tag { return .picture(picture) }
            // Count capture and network time towards the interval. A cached
            // picture must never start a second full wait.
            let seen = lastScroll
            while lastScroll == seen, latest?.taken == picture.taken {
                let remaining = picture.taken + .seconds(pace) - ContinuousClock.now
                if remaining <= .zero { break }
                try await Task.sleep(for: min(remaining, .milliseconds(30)))
                if isGone() { return .unchanged }
                if ended.contains(view) { return .ended }
            }
        } while Date() < end && !isGone()
        return ended.contains(view) ? .ended : .unchanged
    }

    /// Several phones share a picture, and nobody can make the Mac take more than one at a time.
    private var taking: Task<Picture, Error>?
    private func picture() async throws -> Picture {
        if let latest, latest.taken >= lastScroll, ContinuousClock.now - latest.taken < .seconds(pace) { return latest }
        if let taking { return try await taking.value }
        // Fan out the finished picture, including its tag. Only the originating
        // task may populate the cache, and only while its view is still live.
        let task = Task<Picture, Error> {
            let taken = ContinuousClock.now
            let jpeg = try await take()
            try Task.checkCancellation()
            let tag = await Task.detached(priority: .utility) {
                SHA256.hash(data: jpeg).prefix(12).map { String(format: "%02x", $0) }.joined()
            }.value
            try Task.checkCancellation()
            return Picture(tag: tag, jpeg: jpeg, taken: taken)
        }
        taking = task
        defer { if taking == task { taking = nil } }
        let picture = try await task.value
        if taking == task {
            if latest?.tag != picture.tag { lastChange = picture.taken }
            latest = picture
        }
        return picture
    }

    /// Whether a view may go on that gets a video, asked again and again while it does.
    func mayStay(_ view: String, _ phone: UUID, _ name: String) -> Bool {
        guard !ended.contains(view) else { return false }
        stay(view, phone, name)
        return true
    }
    func left(_ view: String) {
        watching[view] = nil
        if watching.isEmpty { leaving?.cancel(); leave() }
    }

    /// Whether somebody at the Mac ended this view.
    func hasEnded(_ view: String) -> Bool { ended.contains(view) }
    func marks(of view: String) -> ScrollMarks {
        if let known = marks[view] { return known }
        if marks.count > 20 { marks = marks.filter { watching[$0.key] != nil } }
        let new = ScrollMarks()
        marks[view] = new
        return new
    }
    /// A phone has just scrolled. Whoever gets pictures gets the next one at once, and none from before.
    func scrolled(_ id: UInt32, in view: String) {
        lastScroll = .now
        marks(of: view).add(id, at: lastScroll)
    }

    /// Where a video comes from. Tests replace it.
    var source: () -> any VideoSource = { ScreenSource() }

    private func stay(_ view: String, _ phone: UUID, _ name: String) {
        watching[view] = (phone, Date() + leavesAfter)
        if watcher != name { watcher = name }
        if awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "A phone is watching the screen")
            showSign()
        }
        guard leaving == nil else { return }
        leaving = Task {
            while !watching.isEmpty {
                do { try await Task.sleep(for: .seconds(min(0.5, leavesAfter / 4))) } catch { return }
                watching = watching.filter { $0.value.until > Date() }
                // Claude doesn't see the sign, so its clicks have to go through; the user can still press Stop.
                sign?.ignoresMouseEvents = Session.shared.isWorking && !ComputerControl.shared.humanIsActive
            }
            leave()
        }
    }

    private func leave() {
        taking?.cancel()
        taking = nil
        (watcher, latest, leaving, marks) = (nil, nil, nil, [:])
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        sign?.orderOut(nil)
    }

    /// The Stop button on the sign, and a phone that is removed or leaves.
    func end(_ phone: UUID? = nil) {
        for (view, who) in watching where phone == nil || who.phone == phone { ended.insert(view); watching[view] = nil }
        if ended.count > 200 { ended.removeAll() }
        if watching.isEmpty { leaving?.cancel(); leave() }
    }

    // MARK: The sign

    private func showSign() {
        guard Bundle.main.bundleIdentifier != nil else { return }   // not in tests
        let panel = sign ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            (p.level, p.isOpaque, p.backgroundColor, p.hasShadow, p.isReleasedWhenClosed) = (.statusBar, false, .clear, true, false)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: WatchSign().inOwnLanguage())
            return p
        }()
        sign = panel
        let size = panel.contentView?.fittingSize ?? CGSize(width: 260, height: 40)
        if let area = NSScreen.main?.visibleFrame { panel.setFrame(CGRect(x: area.maxX - size.width - 12, y: area.maxY - size.height - 8, width: size.width, height: size.height), display: true) }
        panel.orderFrontRegardless()
    }
}

struct WatchSign: View {
    @ObservedObject private var watch = ScreenWatch.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.fill").foregroundStyle(Brand.coral)
            Text("\(watch.watcher ?? "Your phone") is watching this screen").font(.callout).lineLimit(1)
            Button("Stop") { watch.end() }.buttonStyle(.glass).controlSize(.small)
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7)
        .frame(maxWidth: 380)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }
}
