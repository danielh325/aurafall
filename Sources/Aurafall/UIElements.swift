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
        // Normalize before counting. CRLF, for instance, changes character
        // boundaries when the line feed becomes a space. Only scan the rest
        // when the sample doesn't prove we need an ellipsis.
        func normalized(_ input: String) -> String {
            input.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        }
        let sample = s.prefix(textLimit + 16)
        let head = normalized(String(sample))
        if head.count > textLimit { return String(head.prefix(textLimit)) + "…" }
        guard sample.endIndex != s.endIndex else { return head }
        let full = normalized(s)
        return full.count > textLimit ? String(full.prefix(textLimit)) + "…" : full
    }

    var actionable: Bool { UIElementRules.actionableRoles.contains(role) }
}

enum UIElementRules {
    static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem",
        "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField", "AXComboBox", "AXSlider", "AXLink",
        "AXDisclosureTriangle", "AXIncrementor", "AXStepper", "AXColorWell", "AXTab", "AXSwitch", "AXRow", "AXCell",
        "AXDockItem", "AXDateField", "AXTimeField", "AXDateTimeArea",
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
    static let mostVisited = 4000

    static func collect<E>(roots: [E], children: (E) -> [E], info: (E, String?) -> UIElementInfo, subrole: (E) -> String?,
                           maxDepth: Int = 40, maxVisited: Int = mostVisited, until deadline: Date = .distantFuture) -> [(info: UIElementInfo, element: E)] {
        collect(roots: roots, inspect: { element, layer, descend in
            let item = info(element, layer)
            guard !UIElementRules.prunedRoles.contains(item.role) else { return (item, nil, []) }
            return (item, layer == nil ? subrole(element) : nil, descend ? children(element) : [])
        }, maxDepth: maxDepth, maxVisited: maxVisited, until: deadline)
    }

    static func collect<E>(roots: [E], inspect: (E, String?, Bool) -> (UIElementInfo, String?, [E]),
                           maxDepth: Int = 40, maxVisited: Int = mostVisited, until deadline: Date = .distantFuture) -> [(info: UIElementInfo, element: E)] {
        var out: [(info: UIElementInfo, element: E)] = []
        var stack: [(E, Int, String?)] = roots.reversed().map { ($0, 0, nil) }
        var visited = 0
        while let (el, depth, inherited) = stack.popLast(), visited < maxVisited, Date() < deadline {
            visited += 1
            let (item, subrole, children) = inspect(el, inherited, depth < maxDepth)
            var i = item
            if UIElementRules.prunedRoles.contains(i.role) { continue }
            let layer = inherited ?? UIElementRules.layerRoles[i.role] ?? subrole.flatMap { UIElementRules.layerRoles[$0] }
            i.layer = layer
            if UIElementRules.listable(i) { out.append((i, el)) }
            guard depth < maxDepth else { continue }
            for c in children.reversed() { stack.append((c, depth + 1, layer)) }
        }
        return out
    }
}

enum UIElementOrdering {
    static func group(_ i: UIElementInfo) -> Int {
        (i.layer == nil ? 3 : 0) + (i.actionable ? (i.enabled ? 0 : 1) : 2)
    }

    /// Open menus/sheets/popovers/dialogs first (a cap must never cut them), then enabled controls, then
    /// disabled controls, then text and images; each group in reading order. Returns the kept items and
    /// whether any were cut.
    static func ordered<E>(_ items: [(info: UIElementInfo, element: E)], limit: Int = UIElementRules.defaultLimit)
        -> (items: [(info: UIElementInfo, element: E)], truncated: Bool) {
        // Compute expensive role lookups once. Sort lightweight indices so
        // elements and their strings never move through the comparison loop.
        let keys = items.indices.map { index in
            let item = items[index].info, frame = item.frame ?? .zero
            return (group(item), Int(frame.minY) / 8, Int(frame.minX), index)
        }
        let ordered = keys.sorted { $0 < $1 }
        return (ordered.prefix(max(0, limit)).map { items[$0.3] }, items.count > limit)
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

    /// What was last noted of an element.
    func last(where isIt: (E) -> Bool) -> UIElementInfo? { items.last { isIt($0.element) }?.info }

    subscript(number: Int) -> (info: UIElementInfo, element: E)? {
        items.indices.contains(number - first) ? items[number - first] : nil
    }
}

/// Is the element still the one the table listed? nil when yes, otherwise why not.
enum UIElementCheck {
    /// Frames may differ by this much (points) from rounding alone.
    static let tolerance: CGFloat = 1

    /// `scrolled`: how far the page has moved since. What moved along with it is still the same.
    static func changed(_ then: UIElementInfo, _ now: UIElementInfo?, scrolled: @autoclosure () -> CGVector = .zero) -> String? {
        guard let now else { return "element gone" }
        if now.role != then.role { return "role changed" }
        if now.name != then.name { return "label changed" }
        guard let a = then.frame, let b = now.frame else { return "frame unknown" }
        func isThere(_ by: CGVector) -> Bool {
            [b.minX - a.minX - by.dx, b.minY - a.minY - by.dy, b.width - a.width, b.height - a.height].allSatisfy { abs($0) <= tolerance }
        }
        return isThere(.zero) || isThere(scrolled()) ? nil : "moved or resized"
    }
}

/// Reuse only the most recent listing. Keep the handles in ElementBook so
/// eviction, a new window or a replacement control forces a fresh list.
struct ElementListing {
    let app: String, title: String, mapping: ScreenMapping, truncated: Bool
    let first: Int, count: Int

    func matches<E>(_ items: [(info: UIElementInfo, element: E)], in book: ElementBook<E>,
                    app: String, title: String, mapping: ScreenMapping, truncated: Bool,
                    same: (E, E) -> Bool) -> Bool {
        guard self.app == app, self.title == title, self.mapping == mapping,
              self.truncated == truncated, count == items.count, count > 0 else { return false }
        for (i, current) in items.enumerated() {
            guard let old = book[first + i], old.info == current.info,
                  same(old.element, current.element) else { return false }
        }
        return true
    }

    var reminder: String { "Same controls #\(first)–#\(first + count - 1)." }
}
