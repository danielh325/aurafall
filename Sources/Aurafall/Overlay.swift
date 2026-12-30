import AppKit
import Combine
import SwiftUI

/// Click-through, full-screen windows (one per display) that draw what is pointed out,
/// and a glow around the cursor while the agent drives it.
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
            MainActor.assumeIsolated {
                let at = CGEvent(source: nil)?.location ?? .zero
                OverlayController.shared.ripple(at: at, agent: synthetic)
                if !synthetic { Session.shared.dismiss { $0.outline.contains(at) } }   // the user did what was shown
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: press)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { press($0); return $0 }
        // A drawing that has nothing to follow would now point at the wrong thing.
        NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { _ in MainActor.assumeIsolated { Session.shared.dismiss { $0.element == nil } } }
        // Only the text boxes take clicks; what they point at has to stay clickable.
        Session.shared.$hoveredOverlayItem.sink { item in MainActor.assumeIsolated { OverlayController.shared.windows.forEach { $0.ignoresMouseEvents = item == nil } } }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { _ in Task { @MainActor in OverlayController.shared.rebuild() } }
            .store(in: &bag)
    }

    func updateHover() {
        let session = Session.shared
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let hit = session.isWorking ? nil : session.annotations.first { $0.text != nil && $0.box.insetBy(dx: -8, dy: -8).contains(mouse) }?.id
        if session.hoveredOverlayItem != hit { session.hoveredOverlayItem = hit }
    }

    /// Coral ring that bursts from clicks only while Aurafall is actively running a task.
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
        windows = zip(NSScreen.screens, Pointing.screens).map { screen, place in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.ignoresMouseEvents = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: OverlayView(screenRect: place.whole).environmentObject(Session.shared).environmentObject(AppSettings.shared).inOwnLanguage())
            w.setFrame(screen.frame, display: false)
            return w
        }
        refresh()
    }
}

struct OverlayView: View {
    @EnvironmentObject var session: Session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let screenRect: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(session.annotations.filter { onScreen($0.target.center) }) { a in
                PointerView(annotation: a)
                    .offset(x: a.target.minX - screenRect.minX, y: a.target.minY - screenRect.minY)
                    .transition(.opacity)
            }
            ForEach(session.ripples.filter { onScreen($0.at) }) { r in
                ClickRippleView().position(local(r.at))
            }
            if session.isWorking { AgentCursorGlow(origin: screenRect.origin) }
        }
        .frame(width: screenRect.width, height: screenRect.height, alignment: .topLeading)
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: session.annotations)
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

/// Draws around the target, with the text box beside it and an arrow between them. Its origin is the target's top left corner.
struct PointerView: View {
    let annotation: Annotation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: CGFloat = 0
    @State private var textShown = false

    var body: some View {
        let origin = annotation.target.origin, box = annotation.box.offsetBy(dx: -origin.x, dy: -origin.y)
        ZStack(alignment: .topLeading) {
            ink(shape(annotation.outline.offsetBy(dx: -origin.x, dy: -origin.y)))
            if let arrow = Pointing.arrow(annotation) { ink(path(arrow, from: origin)) }
            if let text = annotation.text {
                PointerText(annotation: annotation)
                    .overlay(alignment: .topLeading) { RemoveButton(id: annotation.id).offset(x: -8, y: -8) }
                    .scaleEffect(textShown || reduceMotion ? 1 : 0.92)
                    .opacity(textShown ? 1 : 0)
                    .frame(width: Pointing.width(for: text), alignment: .leading)   // what it was measured with, so its lines break the same
                    .offset(x: box.minX, y: box.minY)
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) { textShown = true }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45).delay(0.08)) { drawn = 1 }
        }
    }

    /// A coloured line with a light edge, so it shows on any background.
    private func ink(_ path: Path) -> some View {
        ZStack {
            path.trim(from: 0, to: drawn).stroke(.white.opacity(0.9), style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
            path.trim(from: 0, to: drawn).stroke(annotation.color, style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
        .allowsHitTesting(false)
    }

    private func shape(_ r: CGRect) -> Path {
        switch annotation.shape {
        case .rect: Path(roundedRect: r, cornerRadius: min(12, r.height / 3), style: .continuous)
        case .circle, .dot: Path(ellipseIn: r)
        case .underline: Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
        case .arrow, .text: Path()
        }
    }

    private func path(_ arrow: (tail: CGPoint, bend: CGPoint, tip: CGPoint), from origin: CGPoint) -> Path {
        let tail = arrow.tail - origin, bend = arrow.bend - origin, tip = arrow.tip - origin
        return Path { p in
            p.move(to: tail)
            p.addQuadCurve(to: tip, control: bend)
            let angle = atan2(tip.y - bend.y, tip.x - bend.x), length: CGFloat = 12
            for side in [-1.0, 1.0] {
                p.move(to: CGPoint(x: tip.x - length * cos(angle + side * .pi / 5.5), y: tip.y - length * sin(angle + side * .pi / 5.5)))
                p.addLine(to: tip)
            }
        }
    }
}

/// The text box of something pointed out: the same glass as a reply, only as wide as its text.
struct PointerText: View {
    let annotation: Annotation
    var body: some View {
        ReplyCard(text: annotation.step?.text ?? annotation.text ?? "", size: annotation.fontSize, step: annotation.step?.number, width: nil)
    }
}

/// The × that appears at a text box's upper left while the mouse is on it.
struct RemoveButton: View {
    @EnvironmentObject var session: Session
    let id: UUID
    var body: some View {
        if session.hoveredOverlayItem == id {
            Button { session.dismiss { $0.id == id } } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Close")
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
