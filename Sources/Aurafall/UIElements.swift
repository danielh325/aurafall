import CoreGraphics
import Foundation

/// What we know about one UI element. Pure value so ordering, rendering and the stale check are testable
/// without the Accessibility API.
struct UIElementInfo: Equatable {
    var role: String
    /// Title, description or placeholder: what the element is called. Not its value, so typing does not make it stale.
    var name: String
    var value: String
    /// Global Quartz points (top-left origin).
    var frame: CGRect?
    var enabled: Bool
    /// "menu", "sheet", "popover" or "dialog" when the element sits in one that is open (it is on top).
    var layer: String?

    static let textLimit = 80

    static func clean(_ parts: [String?]) -> String {
        var seen: [String] = []
        for p in parts {
            guard let s = p?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !seen.contains(s) else { continue }
            seen.append(s)
        }
        return trim(seen.joined(separator: " — "))
    }

    static func trim(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > textLimit ? String(one.prefix(textLimit)) + "…" : one
    }

    var actionable: Bool { UIElementRules.actionableRoles.contains(role) }
}

enum UIElementRules {
    static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem",
        "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField", "AXComboBox", "AXSlider", "AXLink",
        "AXDisclosureTriangle", "AXIncrementor", "AXStepper", "AXColorWell", "AXTab", "AXSwitch", "AXRow", "AXCell",
        "AXDockItem",
    ]
    static let textRoles: Set<String> = ["AXStaticText", "AXImage", "AXHeading", "AXValueIndicator", "AXProgressIndicator"]
    /// Subtrees that are pure noise for the model.
    static let prunedRoles: Set<String> = ["AXScrollBar", "AXGrowArea", "AXMenuBar"]
    /// Roles (or subroles) that open a layer on top of the window.
    static let layerRoles: [String: String] = [
        "AXMenu": "menu", "AXSheet": "sheet", "AXPopover": "popover", "AXDialog": "dialog", "AXSystemDialog": "dialog",
    ]
    static let defaultLimit = 150

    /// Whether the element belongs in the list at all.
    static func listable(_ i: UIElementInfo) -> Bool {
        guard let f = i.frame, f.width >= 1, f.height >= 1 else { return false }
        if i.actionable { return true }
        return textRoles.contains(i.role) && !(i.name.isEmpty && i.value.isEmpty)
    }
}

/// Pre-order walk collecting listable elements, tracking which open layer each one is in.
enum UIElementCollector {
    static func collect<E>(roots: [E], children: (E) -> [E], info: (E, String?) -> UIElementInfo, subrole: (E) -> String?,
                           maxDepth: Int = 40, maxVisited: Int = 4000, until deadline: Date = .distantFuture) -> [(info: UIElementInfo, element: E)] {
        var out: [(info: UIElementInfo, element: E)] = []
        var stack: [(E, Int, String?)] = roots.reversed().map { ($0, 0, nil) }
        var visited = 0
        while let (el, depth, inherited) = stack.popLast(), visited < maxVisited, Date() < deadline {
            visited += 1
            var i = info(el, inherited)
            if UIElementRules.prunedRoles.contains(i.role) { continue }
            let layer = inherited ?? UIElementRules.layerRoles[i.role] ?? subrole(el).flatMap { UIElementRules.layerRoles[$0] }
            i.layer = layer
            if UIElementRules.listable(i) { out.append((i, el)) }
            guard depth < maxDepth else { continue }
            for c in children(el).reversed() { stack.append((c, depth + 1, layer)) }
        }
        return out
    }
}

enum UIElementOrdering {
    /// Open menus/sheets/popovers/dialogs first (a cap must never cut them), then enabled controls, then
    /// disabled controls, then text and images; each group in reading order. Returns the kept items and
    /// whether any were cut.
    static func ordered<E>(_ items: [(info: UIElementInfo, element: E)], limit: Int = UIElementRules.defaultLimit)
        -> (items: [(info: UIElementInfo, element: E)], truncated: Bool) {
        func group(_ i: UIElementInfo) -> Int {
            (i.layer == nil ? 3 : 0) + (i.actionable ? (i.enabled ? 0 : 1) : 2)
        }
        let sorted = items.enumerated().sorted { a, b in
            let fa = a.element.info.frame ?? .zero, fb = b.element.info.frame ?? .zero
            let ka = (group(a.element.info), Int(fa.minY) / 8, Int(fa.minX), a.offset)
            let kb = (group(b.element.info), Int(fb.minY) / 8, Int(fb.minX), b.offset)
            return ka < kb
        }.map(\.element)
        return (Array(sorted.prefix(max(0, limit))), sorted.count > limit)
    }

    /// `#N role "name" = "value" (disabled) (in open menu) @x,y` with the center in screenshot pixels; N counts up from `first`.
    static func render(_ infos: [UIElementInfo], from first: Int = 1, truncated: Bool, toImage: (CGPoint) -> CGPoint) -> String {
        var lines = infos.enumerated().map { n, i -> String in
            let role = i.role.hasPrefix("AX") ? String(i.role.dropFirst(2)).lowercased() : i.role
            var line = "#\(n + first) \(role)"
            if !i.name.isEmpty { line += " \"\(i.name)\"" }
            if !i.value.isEmpty, i.value != i.name { line += " = \"\(i.value)\"" }
            if !i.enabled { line += " (disabled)" }
            if let layer = i.layer { line += " (in open \(layer))" }
            if let f = i.frame {
                let c = toImage(CGPoint(x: f.midX, y: f.midY))
                line += " @\(Int(c.x.rounded())),\(Int(c.y.rounded()))"
            }
            return line
        }
        if truncated { lines.append("…(list capped; act on what is listed, close menus/dialogs, or take a screenshot)") }
        return lines.joined(separator: "\n")
    }
}

/// Elements Claude has been shown, under numbers that are never reused: it often plans several presses from one
/// list, and a newer list must not make "#5" mean something else before they run.
struct ElementBook<E> {
    static var keep: Int { 1000 }
    private var items: [(info: UIElementInfo, element: E)] = []
    private var first = 1   // the number of items[0]

    /// Returns the number given to the first new element.
    mutating func add(_ new: [(info: UIElementInfo, element: E)]) -> Int {
        let start = first + items.count
        items += new
        let old = max(0, items.count - Self.keep)
        items.removeFirst(old)
        first += old
        return start
    }

    subscript(number: Int) -> (info: UIElementInfo, element: E)? {
        items.indices.contains(number - first) ? items[number - first] : nil
    }
}

/// Is the element still the one the table listed? nil when yes, otherwise why not.
enum UIElementCheck {
    /// Frames may differ by this much (points) from rounding alone.
    static let tolerance: CGFloat = 1

    static func changed(_ then: UIElementInfo, _ now: UIElementInfo?) -> String? {
        guard let now else { return "element gone" }
        if now.role != then.role { return "role changed" }
        if now.name != then.name { return "label changed" }
        guard let a = then.frame, let b = now.frame else { return "frame unknown" }
        let deltas = [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height]
        return deltas.contains { abs($0) > tolerance } ? "moved or resized" : nil
    }
}
