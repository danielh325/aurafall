import AppKit
import SwiftUI

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Owns the top-center floating bar window.
@MainActor
final class BarController {
    static let shared = BarController()
    static let size = CGSize(width: 340, height: 300)
    private var panel: KeyablePanel?
    private var previousApp: NSRunningApplication?

    var isVisible: Bool { panel?.isVisible == true }
    /// Where the bar and its reply are, from the top left like everything on the overlay.
    var frame: CGRect {
        guard let panel, panel.isVisible else { return .zero }
        return WindowLayout.topLeft(panel.frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    /// Shows the bar without taking the keyboard, for when nobody asked for it by hand. Tests have no app to show it in.
    func reveal() { if NSApp != nil, !isVisible { show(focus: false) } }

    func show(focus: Bool = true) {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        let panel = self.panel ?? makePanel()
        self.panel = panel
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
        panel?.orderOut(nil)
        OverlayController.shared.refresh()
    }

    /// Shrinks the window to its content so empty space never blocks clicks underneath.
    func fit(height: CGFloat) {
        guard let panel, height > 0 else { return }
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size = CGSize(width: Self.size.width, height: height)
        panel.setFrame(frame, display: true)
    }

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
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { _ in
            // Only react to user drags (mouse held), not our own fit/position calls.
            if NSEvent.pressedMouseButtons != 0 { MainActor.assumeIsolated { BarController.shared.snapAfterDrag() } }
        }
        let host = NSHostingView(rootView: BarView().environmentObject(Session.shared).environmentObject(AppSettings.shared))
        host.sizingOptions = []
        p.contentView = host
        return p
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: Self.anchorX(AppSettings.shared.barAnchor, in: vf), y: vf.maxY - panel.frame.height - 8))
    }

    static func anchorX(_ anchor: String, in vf: CGRect) -> CGFloat {
        switch anchor {
        case "left": vf.minX + 8
        case "right": vf.maxX - size.width - 8
        default: vf.midX - size.width / 2
        }
    }

    /// After the user drags the bar, snap it to the nearest top spot (left, center, right) and remember it.
    func snapAfterDrag() {
        guard let panel, let vf = panel.screen?.visibleFrame else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            Task { try? await Task.sleep(for: .milliseconds(100)); snapAfterDrag() }
            return
        }
        let anchor = ["left", "center", "right"].min { abs(Self.anchorX($0, in: vf) - panel.frame.minX) < abs(Self.anchorX($1, in: vf) - panel.frame.minX) }!
        AppSettings.shared.barAnchor = anchor
        let target = CGPoint(x: Self.anchorX(anchor, in: vf), y: vf.maxY - panel.frame.height - 8)
        guard target != panel.frame.origin else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().setFrameOrigin(target) }
    }
}

extension Notification.Name {
    static let focusBarInput = Notification.Name("focusBarInput")
}

struct BarView: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var agents = AgentJobs.shared
    @FocusState private var inputFocused: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 7) {
            GlassEffectContainer(spacing: 6) {
                bar
            }
            .overlay(alignment: .topLeading) {
                if hovering {
                    Button { BarController.shared.hide() } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 15, height: 15)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("Minimize (\(settings.shortcut.rawValue))")
                    .offset(x: -3, y: -3)
                    .transition(.opacity)
                }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
            statusLabel
            AwaySign()
            if !agents.jobs.isEmpty { AgentChips(agents: agents) }
            if case .confirming(let what) = session.phase {
                ConfirmCard(description: what)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let reply = session.visibleReply {
                ReplyCard(text: reply, size: session.replySize, isQuestion: { if case .asking = session.phase { true } else { false } }())
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(.vertical, 5)
        .frame(width: BarController.size.width)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { session.isPointerOnBar = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { BarController.shared.fit(height: $0.height) }
        .animation(.spring(duration: 0.35), value: session.phase)
        .animation(.spring(duration: 0.35), value: agents.jobs)
        .animation(.spring(duration: 0.35), value: session.visibleReply)
        .onReceive(NotificationCenter.default.publisher(for: .focusBarInput)) { _ in inputFocused = true }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            LogoMark(size: 15, animating: session.isWorking || session.startedEarly)
            TextField(placeholder, text: $session.input, axis: .horizontal)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($inputFocused)
                .onSubmit {
                    session.submit()
                }
                // Like Skydive: Esc in the prompt clears a draft first; otherwise it stops.
                .onKeyPress(.escape) {
                    if !session.input.isEmpty { session.input = ""; return .handled }
                    return session.isWorking ? .ignored : { session.stop(); return .handled }()
                }
            Button { Voice.shared.toggle() } label: {
                Image(systemName: session.micOn ? "waveform" : "mic.fill")
                    .symbolEffect(.variableColor.iterative, isActive: session.micOn)
                    .font(.system(size: 11))
                    .foregroundStyle(session.micOn ? Brand.coral : .secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("d", modifiers: .command)
            .help(session.micOn ? "Stop listening (⌘D)" : "Speak (⌘D)")
            if !session.input.isEmpty {
                Button { session.submit() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 15)).foregroundStyle(Brand.coral)
                }
                .buttonStyle(.plain)
            }
            if session.isWorking { stopButton }
        }
        .padding(.leading, 8)
        .padding(.trailing, session.isWorking ? 4 : 8)
        .frame(height: 30)
        .frame(maxWidth: 290)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var stopButton: some View {
        Button { session.stop() } label: {
            Image(systemName: "stop.fill").font(.system(size: 9, weight: .semibold)).frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.red.opacity(0.35)).interactive(), in: .circle)
        .help("Stop (Esc Esc)")
        .transition(.scale.combined(with: .opacity))
    }

    /// Also brings back the last reply once it has gone.
    private var statusLabel: some View {
        let canReopen = session.replyIsRead && session.reply?.isEmpty == false
        return HStack(spacing: 5) {
            if session.isWorking { ProgressView().controlSize(.mini) }
            Text(session.statusLabel)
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
        if case .asking = session.phase { return "Type your answer…" }
        return session.isWorking ? "Tell \(AppName.current) what to change…" : "Ask \(AppName.current) to do anything"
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
                .frame(maxWidth: 290)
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
    var width: CGFloat? = 290   // nil: only as wide as the text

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
                    Text("About to: \(description)").font(.system(size: 12, weight: .semibold))
                    Text(session.confirmNeedsYes ? (PhoneLink.shared.origin == nil ? "Waiting for your yes" : "Waiting for a yes, here or on the phone") : "Continuing automatically · Tab to do it now").font(.system(size: 10)).foregroundStyle(.secondary)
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
        .frame(maxWidth: 290)
        .glassEffect(.regular.tint(Brand.coral.opacity(0.15)), in: .rect(cornerRadius: 14))
    }
}
