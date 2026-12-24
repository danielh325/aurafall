import AppKit
import Combine
import SwiftUI

/// Click-through, full-screen windows (one per display) that draw annotations,
/// floating text, and a glow around the cursor while the agent drives it.
@MainActor
final class OverlayController {
    static let shared = OverlayController()
    private var windows: [NSWindow] = []
    private var bag: Set<AnyCancellable> = []

    func start() {
        rebuild()
        let track: (NSEvent) -> Void = { _ in MainActor.assumeIsolated { OverlayController.shared.updateHover() } }
        NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: track)
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { track($0); return $0 }
        let press: (NSEvent) -> Void = { e in
            let synthetic = e.cgEvent?.getIntegerValueField(.eventSourceUserData) == ComputerControl.syntheticMarker
            MainActor.assumeIsolated { OverlayController.shared.ripple(at: CGEvent(source: nil)?.location ?? .zero, agent: synthetic) }
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: press)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { press($0); return $0 }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { _ in Task { @MainActor in OverlayController.shared.rebuild() } }
            .store(in: &bag)
    }

    func updateHover() {
        let session = Session.shared
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let pad: CGFloat = 24
        // shortcut: floating-text hit area is approximated as 340×(lines×size) above its anchor.
        let hit = session.isWorking ? nil :
            session.annotations.first { $0.rect.insetBy(dx: -pad, dy: -pad).contains(mouse) }?.id ??
            session.floatingTexts.first { ft in
                guard let at = ft.at else { return false }
                let h = CGFloat(ft.text.split(separator: "\n").count) * ft.size * 1.4 + 20
                return CGRect(x: at.x - 170, y: at.y - 34 - h / 2, width: 340, height: h).insetBy(dx: -pad, dy: -pad).contains(mouse)
            }?.id
        if session.hoveredOverlayItem != hit { session.hoveredOverlayItem = hit }
        windows.forEach { $0.ignoresMouseEvents = hit == nil }
    }

    /// Coral ring that bursts from clicks only while Freefall is actively running a task.
    func ripple(at p: CGPoint, agent: Bool) {
        let session = Session.shared
        guard session.isOpen, session.isWorking else { return }
        let r = ClickRipple(at: p)
        session.ripples.append(r)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.rippleSeconds))
            session.ripples.removeAll { $0.id == r.id }
        }
    }
    static let rippleSeconds = 0.7

    func refresh() {
        windows.forEach { Session.shared.isOpen ? $0.orderFrontRegardless() : $0.orderOut(nil) }
    }

    private func rebuild() {
        windows.forEach { $0.close() }
        windows = NSScreen.screens.map { screen in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.ignoresMouseEvents = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: OverlayView(screenRect: Self.cgRect(of: screen)).environmentObject(Session.shared).environmentObject(AppSettings.shared))
            w.setFrame(screen.frame, display: false)
            return w
        }
        refresh()
    }

    /// Screen frame in global CG coordinates (top-left origin of the primary display).
    static func cgRect(of screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        return CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
    }
}

struct OverlayView: View {
    @EnvironmentObject var session: Session
    let screenRect: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(session.annotations.filter { onScreen($0.rect.center) }) { a in
                AnnotationView(annotation: a, origin: screenRect.origin)
                RemoveButton(id: a.id).position(local(a.rect.origin) - CGPoint(x: 14, y: 14))
            }
            ForEach(session.floatingTexts.filter { $0.at.map(onScreen) ?? false }) { ft in
                FloatingTextView(text: ft.text, size: ft.size)
                    .overlay(alignment: .topLeading) { RemoveButton(id: ft.id) }
                    .position(local(ft.at!) + CGPoint(x: 0, y: -34))
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            ForEach(session.ripples.filter { onScreen($0.at) }) { r in
                ClickRippleView().position(local(r.at))
            }
            if session.isWorking { AgentCursorGlow(origin: screenRect.origin) }
        }
        .frame(width: screenRect.width, height: screenRect.height, alignment: .topLeading)
        .animation(.spring(duration: 0.4), value: session.annotations)
        .animation(.spring(duration: 0.4), value: session.floatingTexts)
    }

    private func onScreen(_ p: CGPoint) -> Bool { screenRect.contains(p) }
    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screenRect.minX, y: p.y - screenRect.minY) }
}

struct ClickRippleView: View {
    @State private var on = false
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Brand.peach.opacity(0.55), Brand.coral.opacity(0.25), .clear], center: .center, startRadius: 0, endRadius: 30))
            Circle().strokeBorder(LinearGradient(colors: [Brand.peach, Brand.coral, Brand.ember], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: on ? 1.5 : 4)
                .shadow(color: Brand.coral.opacity(0.8), radius: 6)
        }
        .frame(width: 56, height: 56)
        .scaleEffect(on ? 1.25 : 0.2)
        .opacity(on ? 0 : 1)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: OverlayController.rippleSeconds)) { on = true } }
    }
}

struct FloatingTextView: View {
    @EnvironmentObject var settings: AppSettings
    let text: String
    var size: CGFloat = 14
    var body: some View {
        Text(text.plainText)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(settings.replyText)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 320)
            .fixedSize()
            .glassEffect(settings.replyBackground.map { .regular.tint($0.opacity(0.85)) } ?? .regular, in: .rect(cornerRadius: 14))
    }
}

struct AnnotationView: View {
    let annotation: Annotation
    let origin: CGPoint
    @State private var drawn: CGFloat = 0

    var body: some View {
        let r = annotation.rect.offsetBy(dx: -origin.x, dy: -origin.y)
        ZStack(alignment: .topLeading) {
            shape(in: r)
                .trim(from: 0, to: drawn)
                .stroke(annotation.color, style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .shadow(color: annotation.color.opacity(0.6), radius: 6)
            if annotation.kind == .dot {
                Circle().fill(annotation.color).frame(width: 16, height: 16).position(r.center)
            }
            if let label = annotation.label {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .fixedSize()
                    .glassEffect(.regular.tint(annotation.color.opacity(0.35)), in: .capsule)
                    .position(x: r.midX, y: r.maxY + 22)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.5)) { drawn = 1 } }
    }

    private func shape(in r: CGRect) -> Path {
        var p = Path()
        switch annotation.kind {
        case .circle: p.addEllipse(in: r.insetBy(dx: -8, dy: -8))
        case .rect: p.addRoundedRect(in: r.insetBy(dx: -6, dy: -6), cornerSize: CGSize(width: 8, height: 8))
        case .underline:
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        case .dot: break
        case .arrow:
            let tip = r.center
            let tail = (annotation.arrowFrom ?? CGPoint(x: tip.x - 100, y: tip.y - 80)) - origin
            p.move(to: tail); p.addLine(to: tip)
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            for side in [-1.0, 1.0] {
                p.move(to: tip)
                p.addLine(to: CGPoint(x: tip.x - 18 * cos(angle + side * .pi / 7), y: tip.y - 18 * sin(angle + side * .pi / 7)))
            }
        }
        return p
    }
}

/// The × that appears at an annotation's upper-left while the mouse hovers it.
struct RemoveButton: View {
    @EnvironmentObject var session: Session
    let id: UUID
    var body: some View {
        if session.hoveredOverlayItem == id {
            Button { session.removeOverlayItem(id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .transition(.scale.combined(with: .opacity))
        }
    }
}

/// A soft glowing ring that follows the cursor while the agent is in control.
struct AgentCursorGlow: View {
    let origin: CGPoint
    @State private var location = CGPoint(x: -100, y: -100)
    @State private var pulse = false
    private let timer = Timer.publish(every: 1 / 60, on: .main, in: .common).autoconnect()

    var body: some View {
        Circle()
            .strokeBorder(AngularGradient(colors: [Brand.coral, Brand.ember, Brand.peach, Brand.coral], center: .center), lineWidth: 2.5)
            .frame(width: pulse ? 44 : 34, height: pulse ? 44 : 34)
            .shadow(color: Brand.coral.opacity(0.7), radius: 8)
            .position(location)
            .onReceive(timer) { _ in location = (CGEvent(source: nil)?.location ?? .zero) - origin }
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } }
            .allowsHitTesting(false)
    }
}

extension CGRect { var center: CGPoint { CGPoint(x: midX, y: midY) } }
extension CGPoint {
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
}
