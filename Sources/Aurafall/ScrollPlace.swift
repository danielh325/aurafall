import AppKit
import ApplicationServices

/// Where to scroll for somebody who only sees a picture of the window: on its main part, not on a list at the side or something that doesn't move.
@MainActor
enum ScrollPlace {
    /// `scrolls`: it has more than fits, as far as the app tells.
    struct Area: Equatable { let frame: CGRect, scrolls: Bool }

    /// The pointer stays if it is in the main part already; else that part's middle. Without any: near the middle of the window.
    nonisolated static func target(in window: CGRect, areas: [Area], pointer: CGPoint) -> CGPoint {
        let seen = areas.map { Area(frame: $0.frame.intersection(window), scrolls: $0.scrolls) }.filter { !$0.frame.isNull && $0.frame.width >= 80 && $0.frame.height >= 80 }
        func size(_ area: Area) -> CGFloat { area.frame.width * area.frame.height }
        // One that may not scroll only counts if no other is there, or all others are tiny next to it.
        let sure = seen.filter(\.scrolls).max { size($0) < size($1) }, any = seen.max { size($0) < size($1) }
        guard let main = sure.flatMap({ size($0) * 6 >= size(any!) ? $0 : nil }) ?? any else {
            return window.insetBy(dx: window.width * 0.25, dy: window.height * 0.15).contains(pointer) ? pointer : CGPoint(x: window.midX, y: window.midY)
        }
        let isElsewhere = seen.contains { $0 != main && $0.frame.contains(pointer) && size($0) < size(main) }   // a small list inside it
        return main.frame.insetBy(dx: 12, dy: 12).contains(pointer) && !isElsewhere ? pointer : CGPoint(x: main.frame.midX, y: main.frame.midY)
    }

    private static var last: (pid: pid_t, window: CGRect, at: Date, areas: [Area])?

    /// The parts of this window that scroll. Whoever taps waits to see it move, so it takes what it finds in a moment, and asks again only after some seconds.
    static func areas(of pid: pid_t, in window: CGRect) -> [Area] {
        if let last, last.pid == pid, last.window == window, Date().timeIntervalSince(last.at) < 4 { return last.areas }
        let app = AX.app(pid, timeout: 0.08), end = Date() + 0.12
        guard let root = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].lazy.compactMap({ AX.element(app, $0) }).first(where: { AX.frame($0).map { near($0, window) } == true }) else { return [] }
        var areas: [Area] = [], line = [root], next = 0
        while next < line.count, next < 400, Date() < end {
            let element = line[next]
            next += 1
            let found = AX.attrs(element, [kAXRoleAttribute, kAXChildrenAttribute, kAXVerticalScrollBarAttribute]), role = found[0] as? String
            if role == kAXScrollAreaRole || role == "AXWebArea", let frame = AX.frame(element) {
                areas.append(Area(frame: frame, scrolls: found[2] != nil || role == "AXWebArea"))
            }
            if role == "AXWebArea" || role == kAXTableRole || role == kAXOutlineRole { continue }   // thousands of things, and none of them says that it scrolls
            line += found[1] as? [AXUIElement] ?? []
        }
        last = (pid, window, Date(), areas)
        return areas
    }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 4 && abs(a.minY - b.minY) < 4 && abs(a.width - b.width) < 8 && abs(a.height - b.height) < 8 }
}
