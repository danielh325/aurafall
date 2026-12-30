import AppKit
import SwiftUI

/// How wide a box has to be for its text: just enough for a few words, and both wider and taller the more there is.
enum TextBox {
    private static let shape = 6.0   // about as many times wider than tall

    /// Up to `line` it stays on one line, and never gets narrower than that again.
    static func width(for text: String, size: CGFloat, weight: NSFont.Weight = .regular, in range: ClosedRange<CGFloat>, oneLineUpTo line: CGFloat = 0) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        // More than this fills the widest box anyway.
        let lines = text.prefix(4000).split(separator: "\n", omittingEmptySubsequences: false).map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
        let longest = lines.max() ?? 0, all = lines.reduce(0, +)
        let even = (all * size * 1.25 * shape).squareRoot()
        let wanted = lines.count > 1 ? max(even, longest) : min(max(even, line), longest)
        // In steps, so that it doesn't twitch with every letter. A little more than measured, or the last word would wrap.
        return min(max(((wanted + 4) / 10).rounded(.up) * 10, range.lowerBound), range.upperBound)
    }
}

/// Where the bar goes on a screen, open and at rest. Everything counts from the bottom left, like windows.
@MainActor struct BarPlace {
    let anchor: String   // left | center | right
    let screen: CGRect, visible: CGRect
    /// Where the camera's notch begins, if there is one.
    var notch: CGFloat?

    init(anchor: String, on s: NSScreen) {
        self.init(anchor: anchor, screen: s.frame, visible: s.visibleFrame, notch: s.auxiliaryTopLeftArea.map(\.maxX))
    }
    init(anchor: String, screen: CGRect, visible: CGRect, notch: CGFloat? = nil) {
        (self.anchor, self.screen, self.visible, self.notch) = (anchor, screen, visible, notch)
    }

    func open(_ size: CGSize) -> CGRect {
        CGRect(origin: CGPoint(x: BarController.anchorX(anchor, in: visible, width: size.width), y: visible.maxY - size.height), size: size)
    }

    /// In the middle there is room in the menu bar, beside the notch, where it is in nobody's way. Its corners belong to the menus and the clock, so there it goes right below.
    func rest(_ size: CGSize) -> CGRect {
        let menuBar = screen.maxY - visible.maxY, margin = BarView.pillMargin
        guard anchor != "left", anchor != "right" else {
            let x = anchor == "left" ? visible.minX + 4 - margin : visible.maxX - 4 - size.width + margin
            return CGRect(origin: CGPoint(x: x, y: visible.maxY - size.height + margin - 2), size: size)
        }
        let x = notch.map { $0 - 4 - size.width + margin } ?? screen.midX - size.width / 2
        let isRoomy = menuBar >= size.height - 2 * margin
        return CGRect(origin: CGPoint(x: x, y: isRoomy ? screen.maxY - (menuBar + size.height) / 2 : visible.maxY - size.height + margin - 2), size: size)
    }

    /// Where a bar goes that was let go with its middle here.
    static func nearest(to x: CGFloat, width: CGFloat, in visible: CGRect) -> String {
        ["left", "center", "right"].min { a, b in
            @MainActor func away(_ anchor: String) -> CGFloat { abs(BarController.anchorX(anchor, in: visible, width: width) + width / 2 - x) }
            return away(a) < away(b)
        }!
    }
}

/// Whether the bar is only a small pill. It is as long as there is nothing to show and nobody is at it.
@MainActor
final class BarRest: ObservableObject {
    static let shared = BarRest()
    @Published private(set) var isResting = false

    /// There is something in it to read, hear or answer.
    var isNeeded = false { didSet { update() } }
    // Published, as the bar also folds and opens with them while it works.
    @Published var hasKeyboard = false { didSet { update() } }
    @Published var isPointerNear = false { didSet { update() } }
    private let patience: Duration
    private var falling: Task<Void, Never>?

    init(patience: Duration = .seconds(1.5)) { self.patience = patience }

    /// Opened by the user or by something that wants to be seen, so it is there for a moment whatever comes next.
    func wake() {
        falling?.cancel()
        falling = nil
        isResting = false
        update()
    }

    private func update() {
        guard !isNeeded, !hasKeyboard, !isPointerNear else {
            falling?.cancel()
            falling = nil
            if isResting { isResting = false }
            return
        }
        guard !isResting, falling == nil else { return }
        falling = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self else { return }
            falling = nil
            isResting = true
        }
    }
}
