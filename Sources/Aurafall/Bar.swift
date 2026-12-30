import AppKit
import SwiftUI

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Holds the bar's views on a canvas that is always the same size, by the edge the bar sits at, and the window shows the part with something on it.
/// SwiftUI lays out for the old size when a window is resized because its content was, which cut the bar off.
private final class BarCanvas: NSView {
    private static let size = CGSize(width: BarController.widths.upperBound + 2 * BarView.margin, height: 2000)
    private let host: NSView

    init(_ host: NSView) {
        self.host = host
        super.init(frame: CGRect(origin: .zero, size: BarController.size))
        addSubview(host)
        align()
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ new: NSSize) {
        super.setFrameSize(new)
        align()
    }

    func align() {
        let x: CGFloat = switch AppSettings.shared.barAnchor { case "left": 0; case "right": bounds.width - Self.size.width; default: (bounds.width - Self.size.width) / 2 }
        host.frame = CGRect(origin: CGPoint(x: x, y: bounds.height - Self.size.height), size: Self.size)
    }
}

/// Owns the top-center floating bar window.
@MainActor
final class BarController {
    static let shared = BarController()
    /// The cards under the bar that have buttons. The window is wider, so that the shadow has room.
    static let width: CGFloat = 220
    static let size = CGSize(width: width + 40, height: 300)
    /// The bar is this wide with nothing in it, and grows with what is said or typed.
    static let widths: ClosedRange<CGFloat> = 250...340
    private var panel: KeyablePanel?
    private var previousApp: NSRunningApplication?
    private var measured = BarMeasure(size: BarController.size, isResting: false)
    private var shrinking: Task<Void, Never>?, watching: Task<Void, Never>?, comingBack: Task<Void, Never>?, lettingGo: Task<Void, Never>?
    private var isDragged = false, aside: [NSWindow] = []
    private var observers: [NSObjectProtocol] = [], clicksElsewhere: Any?, appChanges: Any?

    var isVisible: Bool { panel?.isVisible == true }
    /// Where the bar and its reply are, from the top left like everything on the overlay.
    var frame: CGRect {
        guard let panel, panel.isVisible else { return .zero }
        return WindowLayout.topLeft(panel.frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    func toggle() {
        isVisible && !BarRest.shared.isResting ? hide() : show()
    }

    /// False in tests. NSApp can't tell: it is there as soon as a test makes any window.
    nonisolated static let isInApp = Bundle.main.bundlePath.hasSuffix(".app")

    /// Shows the bar without taking the keyboard, for when nobody asked for it by hand. Tests must not put it on the user's screen.
    func reveal() { if Self.isInApp, !isVisible { show(focus: false) } }

    func show(focus: Bool = true) {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        let panel = self.panel ?? makePanel()
        if self.panel == nil {
            let host = NSHostingView(rootView: BarView(onResize: { BarController.shared.fit($0) }).environmentObject(Session.shared).environmentObject(AppSettings.shared).inOwnLanguage())
            host.sizingOptions = []
            panel.contentView = BarCanvas(host)
        }
        self.panel = panel
        BarRest.shared.wake()
        position(panel)
        Session.shared.isOpen = true
        Session.shared.startReading()   // opening the bar shows the last reply again
        panel.orderFrontRegardless()
        OverlayController.shared.refresh()
        if focus { focusInput() }
        Agent.shared.prewarm()
    }

    func hide() {
        Session.shared.isPointerOnBar = false
        BarRest.shared.isPointerNear = false
        BarRest.shared.hasKeyboard = false
        panel?.orderOut(nil)
        OverlayController.shared.refresh()
    }

    /// Fits the window to its content, so that it never catches more clicks than what can be seen. It gets bigger at once, but smaller only when the content has.
    func fit(_ new: BarMeasure) {
        guard let panel, new.size.width > 0, new.size.height > 0 else { return }
        let changesPlace = new.isResting != measured.isResting, now = panel.frame.size
        measured = new
        shrinking?.cancel()
        if changesPlace {
            if new.isResting {
                Session.shared.isPointerOnBar = false
                if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }   // there is no field any more that could take what is typed
            }
            place(new.size)
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
            return
        }
        place(CGSize(width: max(now.width, new.size.width), height: max(now.height, new.size.height)))
        guard now.width > new.size.width || now.height > new.size.height else { return }
        shrinking = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { place(new.size) }
        }
    }

    private func place(_ size: CGSize) {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        var frame = target(size, on: screen)
        if isDragged { frame.origin = CGPoint(x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - size.height) }   // it is in the user's hand
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        (panel.contentView as? BarCanvas)?.align()   // the place may be another one, at the same size
    }

    private func target(_ size: CGSize, on screen: NSScreen) -> CGRect {
        let place = BarPlace(anchor: AppSettings.shared.barAnchor, on: screen)
        return measured.isResting ? place.rest(size) : place.open(size)
    }

    /// A window that has ignored the mouse once never lets clicks through its clear parts again, so the bar moves to a new one.
    private func renewPanel() {
        guard let old = panel, let host = old.contentView else { return }
        let new = makePanel(), hadKeyboard = old.isKeyWindow
        old.contentView = nil
        new.contentView = host
        new.setFrame(old.frame, display: true)
        panel = new
        if old.isVisible { new.orderFrontRegardless() }
        old.orderOut(nil)
        if hadKeyboard { new.makeKey() }
    }

    // MARK: The mouse

    /// The mouse is on the bar, or has stayed on the pill. It stays open until the mouse has left both, as the pill may not be where the bar opens.
    func pointerArrived() {
        guard let panel, let screen = panel.screen else { return }
        let pill = measured.isResting ? panel.frame : nil
        BarRest.shared.isPointerNear = true
        watching?.cancel()
        watching = Task {
            var missed = 0
            while missed < 3 {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                let area = pill.map { $0.union(target(measured.size, on: screen)) } ?? panel.frame
                missed = area.contains(NSEvent.mouseLocation) ? 0 : missed + 1
            }
            BarRest.shared.isPointerNear = false
        }
    }

    /// Lets the app's own clicks through to what is under its windows. They are aimed by a picture without them, so they never mean the bar's Continue button or a switch in Settings.
    func stepAside(from area: CGRect, for seconds: Double = 0.4) async {
        let height = NSScreen.screens.first?.frame.height ?? 0
        // Not the drawings: they let clicks through while it works, and one that came back catching them would cover the whole screen.
        let inTheWay = (NSApp?.windows ?? []).filter {
            $0.isVisible && ($0 === panel || $0.styleMask.contains(.titled)) && WindowLayout.topLeft($0.frame, primaryHeight: height).intersects(area)
        }
        guard !inTheWay.isEmpty else { return }
        aside += inTheWay.filter { !aside.contains($0) }
        aside.forEach { $0.ignoresMouseEvents = true }
        comingBack?.cancel()
        comingBack = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { comeBack() }
        }
        try? await Task.sleep(for: .milliseconds(50))   // until the window server knows
    }

    private func comeBack() {
        for window in aside { if window === panel { renewPanel() } else { window.ignoresMouseEvents = false } }
        aside = []
    }

    var hasKeyboard: Bool { panel?.isKeyWindow == true }

    func focusInput() {
        panel?.makeKey()
        NotificationCenter.default.post(name: .focusBarInput, object: nil)
    }

    /// Hands the keyboard back to the user's app so synthesized keystrokes land there.
    func releaseFocus() {
        // Only a window that leaves the screen gives up the keyboard; it is back before the next frame.
        if let panel, panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
        // The bar never becomes the front app, so the front app is where the user is now, not where they opened the bar.
        let front = NSWorkspace.shared.frontmostApplication
        (front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? previousApp : front)?.activate()
    }

    private func makePanel() -> KeyablePanel {
        let p = KeyablePanel(contentRect: CGRect(origin: .zero, size: Self.size),
                             styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = [NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { _ in
            // Only react to user drags (mouse held), not our own fit/position calls.
            if NSEvent.pressedMouseButtons != 0 { MainActor.assumeIsolated { BarController.shared.snapAfterDrag() } }
        }]
        for (name, has) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: p, queue: .main) { _ in MainActor.assumeIsolated { BarRest.shared.hasKeyboard = has } })
        }
        // A click in another app takes the keyboard there, whatever macOS says about this window.
        clicksElsewhere = clicksElsewhere ?? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in MainActor.assumeIsolated { BarRest.shared.hasKeyboard = false } }
        appChanges = appChanges ?? NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { BarRest.shared.hasKeyboard = BarController.shared.panel?.isKeyWindow == true }
        }
        return p
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        panel.setFrame(target(measured.size, on: screen), display: true)
        (panel.contentView as? BarCanvas)?.align()
    }

    /// After the place was changed somewhere else than by dragging.
    func moveToAnchor() { if let panel, panel.isVisible { position(panel) } }

    static func anchorX(_ anchor: String, in vf: CGRect, width: CGFloat = size.width) -> CGFloat {
        switch anchor {
        case "left": vf.minX + 8
        case "right": vf.maxX - width - 8
        default: vf.midX - width / 2
        }
    }

    /// After the user drags the bar, snap it to the nearest top spot (left, center, right) and remember it.
    func snapAfterDrag() {
        guard let panel, let screen = panel.screen else { return }
        isDragged = true
        lettingGo?.cancel()   // each bit of a drag comes through here, and one is enough to wait for its end
        guard NSEvent.pressedMouseButtons == 0 else {
            lettingGo = Task {
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { snapAfterDrag() }
            }
            return
        }
        isDragged = false
        AppSettings.shared.barAnchor = BarPlace.nearest(to: panel.frame.midX, width: panel.frame.width, in: screen.visibleFrame)
        (panel.contentView as? BarCanvas)?.align()
        let target = target(measured.size, on: screen)
        guard target != panel.frame else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().setFrame(target, display: true) }
    }
}

extension Notification.Name {
    static let focusBarInput = Notification.Name("focusBarInput")
}

/// How big the bar is with all that hangs under it, and which of its two forms that is.
struct BarMeasure: Equatable { var size: CGSize, isResting: Bool }

struct BarView: View {
    var onResize: (BarMeasure) -> Void = { _ in }
    @EnvironmentObject var session: Session
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var agents = AgentJobs.shared
    @ObservedObject private var away = Away.shared
    @ObservedObject var rest = BarRest.shared
    @FocusState private var inputFocused: Bool
    @State private var hovering = false
    @State private var seenEnd: Away.Ended?   // kept here, as the sign itself goes away with the open bar
    @State private var onPill: Task<Void, Never>?

    /// Around the bar and around the pill, for the shadow.
    static let margin: CGFloat = 20, pillMargin: CGFloat = 4

    var body: some View {
        let isResting = rest.isResting
        Group { if isResting { pill } else { open } }
            .onGeometryChange(for: BarMeasure.self) { BarMeasure(size: $0.size, isResting: isResting) } action: { onResize($0) }
            .frame(width: isResting ? nil : BarController.widths.upperBound + 2 * Self.margin, alignment: side)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side)
            .onChange(of: isNeeded, initial: true) { _, needed in rest.isNeeded = needed }
            .onReceive(NotificationCenter.default.publisher(for: .focusBarInput)) { _ in
                inputFocused = true
                Task { inputFocused = true }   // the field may only be about to come back
            }
    }

    private var isNeeded: Bool {
        session.hasSomethingToShow || (away.ended.map { $0 != seenEnd && $0.why.isNews && !away.isOn } ?? false)
    }

    private var side: Alignment {
        switch settings.barAnchor { case "left": .topLeading; case "right": .topTrailing; default: .top }
    }

    /// All there is of it while nobody needs it: the logo, and whether it keeps the Mac awake or has agents at work.
    private var pill: some View {
        Button { BarController.shared.show() } label: {
            HStack(spacing: 4) {
                LogoMark(size: 14, animating: !agents.running.isEmpty)
                if away.isOn { Image(systemName: "cup.and.saucer.fill").font(.system(size: 8)).foregroundStyle(Brand.coral) }
                if !agents.jobs.isEmpty { Text("\(agents.jobs.count)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6)
            .frame(height: 20)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Open \(AppName.current)")
        .help("Open \(AppName.current) (\(settings.shortcut.rawValue))")
        .padding(Self.pillMargin)
        // Only if the mouse stays, not when it passes on its way to a menu.
        .onHover { isInside in
            onPill?.cancel()
            onPill = !isInside ? nil : Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { BarController.shared.pointerArrived() }
            }
        }
    }

    private var open: some View {
        VStack(alignment: side.horizontal, spacing: 7) {
            // Not in a container when folded: its glass would cover the logo.
            Group { if isCompact { compact } else { GlassEffectContainer(spacing: 6) { bar } } }
            .overlay(alignment: .topLeading) {
                if hovering, !isCompact {
                    Button { BarController.shared.hide() } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 15, height: 15)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("Hide (\(settings.shortcut.rawValue))")
                    .offset(x: -3, y: -3)
                    .transition(.opacity)
                }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
            if !isCompact, canReopen || !["Ready", "Listening"].contains(session.statusLabel) { statusLabel }
            AwaySign(seen: $seenEnd)
            if !agents.jobs.isEmpty { AgentChips(agents: agents) }
            if case .confirming(let what) = session.phase {
                ConfirmCard(description: what)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let reply = session.visibleReply {
                ReplyCard(text: reply, size: session.replySize, isQuestion: isAsking, width: replyWidth(reply))
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .onHover { isInside in
            session.isPointerOnBar = isInside
            if isInside, !isCompact { BarController.shared.pointerArrived() }
            if let preference = session.preference {
                Text(preference).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 8).padding(.vertical, 3).glassEffect(.regular, in: .rect(cornerRadius: 9))
                    .frame(maxWidth: BarController.widths.upperBound).help("From Settings › Teach")
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 14).padding(.horizontal, Self.margin)
        .onDisappear { hovering = false }
        .animation(.spring(duration: 0.35), value: session.phase)
        .animation(.spring(duration: 0.35), value: agents.jobs)
        .animation(.spring(duration: 0.35), value: session.visibleReply)
        .animation(.spring(duration: 0.35), value: session.preference)
        .animation(.spring(duration: 0.25), value: barWidth)
        .animation(.spring(duration: 0.3), value: isCompact)
    }

    private var isAsking: Bool { if case .asking = session.phase { true } else { false } }

    private func replyWidth(_ reply: String) -> CGFloat {
        let around: CGFloat = isAsking ? 42 : 20   // the padding, and the question mark
        return TextBox.width(for: reply.plainText, size: session.replySize, weight: isAsking ? .semibold : .regular, in: 20...(BarController.widths.upperBound - around)) + around
    }

    /// Listening or at work: the bar has its color then.
    private var isActive: Bool { session.micOn || session.isWorking || session.startedEarly }

    /// While it listens or works and nobody is at it, it is only the logo over what it is doing.
    static func isCompact(_ session: Session, _ rest: BarRest) -> Bool {
        (session.micOn || session.isWorking || session.startedEarly) && session.input.isEmpty && !rest.hasKeyboard && !rest.isPointerNear
    }
    private var isCompact: Bool { Self.isCompact(session, rest) }

    private static let button: CGFloat = 26, gap: CGFloat = 6
    private var barWidth: CGFloat {
        let round = CGFloat(2 + (session.input.isEmpty ? 0 : 1) + (isActive ? 1 : 0))   // the logo, the microphone, send and stop
        let around = round * (Self.button + Self.gap) + 2 * Self.gap, range = BarController.widths
        return TextBox.width(for: session.input.isEmpty ? placeholder : session.input, size: 14, in: (range.lowerBound - around)...(range.upperBound - around), oneLineUpTo: range.upperBound - around) + around
    }

    private var bar: some View {
        HStack(alignment: .bottom, spacing: Self.gap) {
            LogoMark(size: 18, animating: session.isWorking || session.startedEarly)
                .frame(width: Self.button, height: Self.button)
                .background(isActive ? .white : .clear, in: .circle)   // orange on orange can't be seen
            TextField(placeholder, text: $session.input, prompt: Text(placeholder).foregroundStyle(isActive ? Color.white.opacity(0.9) : .primary.opacity(0.85)), axis: .vertical)   // .secondary can't be read over a dark window
                .lineLimit(1...8)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? Color.white : .primary)
                .focused($inputFocused)
                .onSubmit {
                    session.submit()
                }
                // Like Skydive: Esc in the prompt clears a draft first; otherwise it stops.
                .onKeyPress(.escape) {
                    if !session.input.isEmpty { session.input = ""; return .handled }
                    return session.isWorking ? .ignored : { session.stop(); return .handled }()
                }
                .frame(minHeight: Self.button)
            Button { Voice.shared.toggle() } label: {
                Image(systemName: session.micOn ? "waveform" : "mic")
                    .symbolEffect(.variableColor.iterative, isActive: session.micOn)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isActive ? Color.white : .primary)
                    .frame(width: Self.button, height: Self.button)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("d", modifiers: .command)
            .help(session.micOn ? "Stop listening (⌘D)" : "Speak (⌘D)")
            .accessibilityLabel(session.micOn ? "Stop listening" : "Speak")
            if !session.input.isEmpty {
                RoundButton(symbol: "arrow.up", name: "Send", size: Self.button, isOnColor: isActive) { session.submit() }
            }
            if isActive { stopButton(size: Self.button, isOnColor: true) }
        }
        .padding(Self.gap)
        .frame(width: barWidth)
        // Not as the glass's tint: that turns grey as soon as another window has the keyboard.
        .background(isActive ? Brand.ember.opacity(0.9) : .clear, in: .rect(cornerRadius: Self.button / 2 + Self.gap))
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Self.button / 2 + Self.gap))
        .animation(.easeOut(duration: 0.25), value: isActive)
    }

    /// The logo opens the whole bar. The mouse alone doesn't, or the stop button would move away from under it.
    private var compact: some View {
        let text = session.heardText ?? session.statusLabel
        return VStack(spacing: -7) {
            Button { BarController.shared.show() } label: {
                LogoMark(size: 50, animating: session.isWorking || session.startedEarly).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Open \(AppName.current) (\(settings.shortcut.rawValue))")
            .accessibilityLabel("Open \(AppName.current)")
            .zIndex(1)
            HStack(alignment: .bottom, spacing: Self.gap) {
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: TextBox.width(for: text, size: 12, weight: .medium, in: 20...(BarController.widths.upperBound - 42), oneLineUpTo: 200), alignment: .leading)
                    .frame(minHeight: 18)
                stopButton(size: 18, isOnColor: false)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
            .glassEffect(.regular, in: .rect(cornerRadius: 15))
        }
    }

    private func stopButton(size: CGFloat, isOnColor: Bool) -> some View {
        RoundButton(symbol: "stop.fill", name: session.isWorking ? "Stop" : "Stop listening", hint: session.isWorking ? "Esc Esc" : nil, size: size, isOnColor: isOnColor) {
            if session.isWorking || !session.micOn { session.stop() } else { Voice.shared.toggle() }
        }
        .transition(.scale.combined(with: .opacity))
    }

    private var canReopen: Bool { session.replyIsRead && session.reply?.isEmpty == false }

    /// Also brings back the last reply once it has gone.
    private var statusLabel: some View {
        HStack(spacing: 5) {
            if session.isWorking { ProgressView().controlSize(.mini) }
            Text(Interface.text(session.statusLabel))
            if QuietHours.isNow() { Image(systemName: "moon.fill").accessibilityLabel("Quiet hours").help("Quiet hours: only quiet answers") }
            if canReopen { Image(systemName: "text.bubble").accessibilityLabel("Show the last reply") }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .glassEffect(.regular, in: .capsule)
        .contentTransition(.opacity)
        .onTapGesture { if canReopen { session.startReading() } }
        .help(canReopen ? "Show the last reply" : "")
        .accessibilityAddTraits(canReopen ? .isButton : [])
    }

    private var placeholder: String {
        if case .asking = session.phase { return tr("Your answer…") }
        if let heard = session.heardText { return heard }
        return session.isWorking ? tr("Change it…") : session.micOn ? tr("Talk or type") : tr("Ask \(AppName.current)…")
    }
}

/// White on the bar's color, or the other way round where there is none.
private struct RoundButton: View {
    let symbol: String, name: String
    var hint: String?
    let size: CGFloat, isOnColor: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(isOnColor ? Brand.ember : .white)
                .frame(width: size, height: size)
                .background(isOnColor ? .white : Brand.ember, in: .circle)
                .contentShape(Rectangle().inset(by: -5))   // easier to hit than it looks
        }
        .buttonStyle(.plain)
        .help(hint.map { "\(name) (\($0))" } ?? name)
        .accessibilityLabel(name)
    }
}

/// One line per background agent: click to read it, × to stop or clear it.
struct AgentChips: View {
    @ObservedObject var agents: AgentJobs

    var body: some View {
        VStack(spacing: 3) {
            ForEach(agents.jobs.suffix(AgentJobs.maxRunning)) { job in
                HStack(spacing: 5) {
                    Button { agents.show(job) } label: {
                        HStack(spacing: 5) {
                            icon(job.state)
                            Text("\(job.name) · \(job.task)").lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    Button { agents.dismiss(job.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .help(job.state == .running ? "Stop this agent" : "Clear")
                        .accessibilityLabel(job.state == .running ? "Stop this agent" : "Clear")
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .frame(maxWidth: BarController.width)
                .glassEffect(.regular, in: .capsule)
            }
        }
    }

    @ViewBuilder private func icon(_ state: AgentJob.State) -> some View {
        switch state {
        case .running: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.coral).accessibilityLabel("Done")
        case .failed: Image(systemName: "exclamationmark.circle").accessibilityLabel("Failed")
        }
    }
}

/// On-screen text reply. Colors follow the user's chosen style; otherwise it's clear glass.
struct ReplyCard: View {
    @EnvironmentObject var settings: AppSettings
    let text: String
    var size: CGFloat = 12
    var isQuestion = false
    var step: Int?
    var width: CGFloat? = BarController.width   // nil: only as wide as the text

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if isQuestion { Image(systemName: "questionmark.bubble.fill").foregroundStyle(Brand.coral) }
            if let step { Image(systemName: "\(step).circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Brand.ember).font(.system(size: size + 2)) }
            Text(text.plainText)
                .font(.system(size: size, weight: isQuestion ? .semibold : .regular))
                .foregroundStyle(settings.replyText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: width, alignment: .leading)
        .glassEffect(settings.replyBackground.map { .regular.tint($0.opacity(0.85)) } ?? .regular, in: .rect(cornerRadius: 14))
    }
}

struct ConfirmCard: View {
    @EnvironmentObject var session: Session
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.white.opacity(0.2), lineWidth: 2.5)
                    Circle().trim(from: 0, to: session.confirmRemaining / max(session.confirmLimit, 0.1))
                        .stroke(Brand.coral, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(session.confirmRemaining.rounded(.up)))").font(.system(size: 9, weight: .bold).monospacedDigit())
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.confirmsTask ? description : tr("About to: \(description)")).font(.system(size: 12, weight: .semibold))
                    Text(session.isReadingAnswer ? "One moment…" : session.confirmsTask && session.confirmNeedsYes ? "Say “yes”, or click Continue" : session.confirmNeedsYes ? (PhoneLink.shared.origin == nil ? "Waiting for your yes" : "Waiting for a yes, here or on the phone") : "Continuing automatically · Tab to do it now").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { session.resolveConfirm(false) }.keyboardShortcut(.cancelAction)
                Button(session.confirmNeedsYes ? "Continue" : "Continue now") { session.resolveConfirm(true) }.keyboardShortcut(.defaultAction).tint(Brand.ember)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(8)
        .frame(width: TextBox.width(for: description, size: 12, weight: .semibold, in: (BarController.width - 46)...(BarController.widths.upperBound - 46)) + 46)   // the clock and the padding
        .glassEffect(.regular.tint(Brand.coral.opacity(0.15)), in: .rect(cornerRadius: 14))
    }
}
