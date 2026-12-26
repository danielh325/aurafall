import AppKit
import SwiftUI

/// Something pointed out on the screen: a shape around it, and what to know about it in a text box beside it.
/// All places are global points with the origin at the top left.
struct Annotation: Identifiable, Equatable {
    enum Shape: String, CaseIterable { case rect, circle, arrow, underline, dot, text }
    let id = UUID()
    var shape = Shape.rect
    var target: CGRect
    var text: String?
    var fontSize: CGFloat = 14
    var color = Brand.coral
    var from: CGPoint?          // where the arrow starts, to show how to drag something
    var element: AXUIElement?   // followed while it moves
    var around: [AXUIElement] = []   // and gone once it is out of these
    var box = CGRect.zero       // the text box

    /// The box, or the tail of an arrow that has no text.
    var needsPlace: Bool { text != nil || (shape == .arrow && from == nil) }
    /// "2. Name it" shows its number as a badge.
    var step: (number: Int, text: String)? {
        guard let match = text?.wholeMatch(of: #/(\d{1,2})[.):]?\s+(.+)/#.dotMatchesNewlines()), let number = Int(match.1) else { return nil }
        return (number, String(match.2))
    }

    /// The edge of the drawn shape.
    var outline: CGRect {
        switch shape {
        case .rect: target.insetBy(dx: -5, dy: -5)
        case .circle:   // around the corners too, so it stays clear of what it shows
            target.insetBy(dx: -(target.width * (2.0.squareRoot() - 1) / 2 + 4), dy: -(target.height * (2.0.squareRoot() - 1) / 2 + 4))
        case .underline: CGRect(x: target.minX, y: target.maxY + 2, width: target.width, height: 3)
        case .dot: CGRect(x: target.midX - 8, y: target.midY - 8, width: 16, height: 16)
        case .arrow, .text: target
        }
    }
}

/// Where text boxes and arrows go. Pure geometry, apart from the two that ask for the screens and the size of a text.
enum Pointing {
    static let gap: CGFloat = 54, margin: CGFloat = 10
    /// The widest a text box gets; an explanation gets more than a few words do.
    static func width(for text: String) -> CGFloat { text.count > 110 ? 330 : 250 }

    /// A place beside the target: on the side facing the middle of the screen, never off it, and off everything in `taken` if it can be.
    /// Inside, at the top, if the target fills the screen.
    static func place(_ size: CGSize, beside target: CGRect, in screen: CGRect, avoiding taken: [CGRect]) -> CGRect {
        let area = screen.insetBy(dx: margin, dy: margin)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: max(area.minX, min(x, area.maxX - size.width)), y: max(area.minY, min(y, area.maxY - size.height))), size: size)
        }
        let right = target.maxX + gap, left = target.minX - gap - size.width, below = target.maxY + gap, above = target.minY - gap - size.height
        let midX = target.midX - size.width / 2, midY = target.midY - size.height / 2
        let sides = [
            (at(right, midY), (area.maxX - right - size.width) / area.width), (at(left, midY), (left - area.minX) / area.width),
            (at(midX, below), (area.maxY - below - size.height) / area.height), (at(midX, above), (above - area.minY) / area.height),
        ].sorted { $0.1 > $1.1 }
        if sides[0].1 < 0 { return at(midX, target.minY + 14) }
        let corners = [at(right, below), at(left, below), at(right, above), at(left, above)]
        // Right beside whatever is in the way, nearest first.
        let detours = taken.flatMap { [at($0.maxX + margin, midY), at($0.minX - margin - size.width, midY), at(midX, $0.maxY + margin), at(midX, $0.minY - margin - size.height)] }
            .sorted { hypot($0.midX - target.midX, $0.midY - target.midY) < hypot($1.midX - target.midX, $1.midY - target.midY) }
        func hidden(_ box: CGRect) -> CGFloat {
            taken.reduce(overlap(box, target) * 4) { $0 + overlap(box.insetBy(dx: -4, dy: -4), $1) }
        }
        return (sides.map(\.0) + corners + detours).enumerated().min { (hidden($0.element), $0.offset) < (hidden($1.element), $1.offset) }!.element
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : both.width * both.height
    }

    /// A slightly bent line from the text to the edge of what it is about; nil if they are too close for one.
    static func arrow(_ a: Annotation) -> (tail: CGPoint, bend: CGPoint, tip: CGPoint)? {
        guard a.shape != .text, a.from != nil || a.needsPlace, a.from != nil || !a.box.intersects(a.outline) else { return nil }
        let goal = a.outline
        let start = a.from ?? nearest(in: a.box, to: goal.center)
        var tip = nearest(in: goal, to: a.from ?? a.box.center)
        if a.shape == .circle {   // on the oval itself
            let d = start - goal.center, reach = hypot(d.x / (goal.width / 2), d.y / (goal.height / 2))
            if reach > 0 { tip = CGPoint(x: goal.midX + d.x / reach, y: goal.midY + d.y / reach) }
        }
        let tail = a.from ?? nearest(in: a.box, to: tip)
        let way = tip - tail, length = hypot(way.x, way.y)
        guard length > 24 else { return nil }
        let unit = CGPoint(x: way.x / length, y: way.y / length), clear: CGFloat = 5
        let from = CGPoint(x: tail.x + unit.x * clear, y: tail.y + unit.y * clear), to = CGPoint(x: tip.x - unit.x * clear, y: tip.y - unit.y * clear)
        let bow = min(26, length * 0.16) * (way.x < 0 ? -1 : 1)   // always bows upwards
        return (from, CGPoint(x: (from.x + to.x) / 2 + unit.y * bow, y: (from.y + to.y) / 2 - unit.x * bow), to)
    }

    /// The point of the rectangle nearest to `p`, but not right at a corner.
    private static func nearest(in r: CGRect, to p: CGPoint) -> CGPoint {
        let x = min(12, r.width / 3), y = min(10, r.height / 3)
        let inX = max(r.minX + x, min(p.x, r.maxX - x)), inY = max(r.minY + y, min(p.y, r.maxY - y))
        if p.y < r.minY || p.y > r.maxY { return CGPoint(x: inX, y: p.y < r.minY ? r.minY : r.maxY) }
        return CGPoint(x: p.x < r.midX ? r.minX : r.maxX, y: inY)
    }

    /// Long enough to notice and read it, five seconds or more. Chinese, Japanese and Korean say more with each character.
    static func readingTime(_ text: String) -> TimeInterval {
        max(5, 2 + text.unicodeScalars.reduce(0) { $0 + ($1.value < 0x1100 ? 1 : 3) } / 17)
    }

    // MARK: On this Mac

    /// Each display: all of it, and the part apps can use.
    @MainActor static var screens: [(whole: CGRect, free: CGRect)] {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { (WindowLayout.topLeft($0.frame, primaryHeight: height), WindowLayout.topLeft($0.visibleFrame, primaryHeight: height)) }
    }

    @MainActor static func size(of a: Annotation) -> CGSize {
        guard let text = a.text else { return .zero }
        let size = NSHostingController(rootView: PointerText(annotation: a).environmentObject(AppSettings.shared))
            .sizeThatFits(in: CGSize(width: width(for: text), height: 2000))
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    /// Gives every text box its place, one after the other.
    @MainActor static func arrange(_ list: [Annotation], avoiding taken: [CGRect]) -> [Annotation] {
        var boxes = taken
        return list.map { a in
            guard a.needsPlace, let screen = screens.first(where: { $0.whole.contains(a.target.center) }) else { return a }
            var placed = a
            placed.box = place(a.box.size, beside: a.outline, in: screen.free, avoiding: boxes + list.filter { $0.id != a.id }.map(\.outline))
            boxes.append(placed.box)
            return placed
        }
    }
}
