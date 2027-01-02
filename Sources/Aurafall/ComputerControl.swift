import AppKit
import CoreGraphics

/// Synthesizes mouse/keyboard input. Every event we post is tagged so the
/// takeover monitor can tell the agent's input apart from the human's.
@MainActor
final class ComputerControl {
    static let shared = ComputerControl()
    private let emit: (CGEvent) -> Void
    init(emit: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.emit = emit
    }
    @TaskLocal static var expectedGeneration: UInt64?
    static let syntheticMarker: Int64 = 0x46_52_45_45   // "FREE"

    /// Last time the human touched mouse/keyboard; the agent yields for `yieldWindow` after it.
    private(set) var lastHumanInput = Date.distantPast
    private let yieldWindow: TimeInterval = 1.5
    private var monitors: [Any] = []
    private(set) var generation: UInt64 = 0
    func interruptInput() { generation &+= 1 }
    func check(_ original: UInt64) throws {
        guard generation == original, Self.expectedGeneration.map({ $0 == generation }) ?? true, !Task.isCancelled, !Tools.isStopped else {
            throw CancellationError()
        }
    }

    var onHumanInput: (() -> Void)?
    var onDoubleEscape: (() -> Void)?
    private var lastEscape = Date.distantPast

    var humanIsActive: Bool { Date().timeIntervalSince(lastHumanInput) < yieldWindow }

    /// Typing or clicking to send a request isn't taking over, so it mustn't hold that request up.
    func requestWasSent() { lastHumanInput = .distantPast }

    func startMonitoring() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel, .leftMouseDragged]
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return }
            if event.type == .keyDown && event.keyCode == 53 { self.handleEscape() }
            self.interruptInput()
            Performance.trace.emitEvent("Takeover")
            self.lastHumanInput = Date()
            self.onHumanInput?()
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handler($0); return $0 }) { monitors.append(local) }
    }

    private func handleEscape() {
        let now = Date()
        if now.timeIntervalSince(lastEscape) < 1.0 { lastEscape = .distantPast; onDoubleEscape?() } else { lastEscape = now }
    }

    // MARK: Mouse

    private func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
        Performance.trace.emitEvent("Input")
        emit(event)
    }

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    func move(to target: CGPoint) async throws {
        let startGeneration = generation
        try check(startGeneration)
        let start = cursor
        guard target != start else { return }
        let settings = AppSettings.shared
        let requested = settings.mouseMoveDuration
        let distance = hypot(target.x - start.x, target.y - start.y)
        let duration = settings.actionSpeed == .fast ? min(requested, distance / 2400) : requested
        let steps = max(1, Int(duration * 120))   // 120 Hz so the glide looks smooth on ProMotion displays
        for i in 1...steps {
            try check(startGeneration)
            let t = Double(i) / Double(steps)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let p = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
            post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
            if i < steps { try await Task.sleep(for: .seconds(duration / Double(steps))) }
        }
    }

    /// How long a click holds the button, as a hand does. While a text field has the cursor, Safari first asks the input method about every event,
    /// and a release right behind its press could reach the page before it, so that the click was lost (WebKit bug 329642). A press has taken up to 92 ms to get there.
    static let hold: Duration = .milliseconds(100)

    func click(at p: CGPoint, button: CGMouseButton = .left, count: Int = 1) async throws {
        guard count >= 1 else { return }
        let startGeneration = generation
        try check(startGeneration)
        try await move(to: p)
        await BarController.shared.stepAside(from: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2), for: 0.4 * Double(count))
        let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        for n in 1...count {
            try check(startGeneration)
            for type in [down, up] {
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                post(e)
                if type == down || n < count { try? await Task.sleep(for: Self.hold) }   // even after a stop the release has to come
            }
        }
        try check(startGeneration)
    }

    func drag(from a: CGPoint, to b: CGPoint) async throws {
        let startGeneration = generation
        try check(startGeneration)
        try await move(to: a)
        await BarController.shared.stepAside(from: CGRect(x: min(a.x, b.x) - 1, y: min(a.y, b.y) - 1, width: abs(a.x - b.x) + 2, height: abs(a.y - b.y) + 2), for: 1.5)
        try check(startGeneration)
        post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left))
        var last = a
        defer { post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: last, mouseButton: .left)) }
        let steps = 20
        for i in 1...steps {
            try check(startGeneration)
            let t = Double(i) / Double(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            last = p
            post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
            try await Task.sleep(for: .milliseconds(12))
        }
        try check(startGeneration)
    }

    func scroll(at p: CGPoint, dx: Int, dy: Int) async throws {
        let startGeneration = generation
        try check(startGeneration)
        try await move(to: p)
        await BarController.shared.stepAside(from: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2))
        // Positive dy scrolls content down (wheel moves toward the user).
        try check(startGeneration)
        post(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(clamping: 0 &- dy), wheel2: Int32(clamping: 0 &- dx), wheel3: 0))
    }

    nonisolated static let pageScroll = 600, edgeScroll = 50_000   // pixels; the second is far enough to reach either end

    /// Scrolls what the pointer is over in the front app, so it carries on wherever the last scroll was; else the window's middle.
    func scrollHere(_ pixels: Int) async throws {
        let startGeneration = generation
        try check(startGeneration)
        try AX.ensureTrusted()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let frame = AppControl.allWindows().first(where: { $0.pid == front && $0.onScreen })?.frame else { throw ToolError.failed("No window to scroll") }
        if pointerIsOverBar || !frame.contains(cursor) { try await move(to: CGPoint(x: frame.midX, y: frame.midY)) }
        try check(startGeneration)
        post(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-pixels), wheel2: 0, wheel3: 0))
    }

    /// For somebody who watches from a phone: they can't see what the pointer happens to rest on, so it goes to the main part of the active window. Without a glide, as they
    /// wait to see it.
    func scrollWatched(_ pixels: Int) async throws {
        let startGeneration = generation
        try AX.ensureTrusted()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let front, let frame = AppControl.allWindows().first(where: { $0.pid == front && $0.onScreen })?.frame else { throw ToolError.failed("No window to scroll") }
        let target = ScrollPlace.target(in: frame, areas: ScrollPlace.areas(of: front, in: frame), pointer: cursor)
        await BarController.shared.stepAside(from: CGRect(x: target.x - 1, y: target.y - 1, width: 2, height: 2))
        try check(startGeneration)
        if target != cursor { post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)) }
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(clamping: 0 &- pixels), wheel2: 0, wheel3: 0)
        wheel?.location = target
        post(wheel)
    }

    private var pointerIsOverBar: Bool {
        NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(NSEvent.mouseLocation) }
    }

    /// Clicks where the user is pointing.
    func clickHere(_ button: CGMouseButton, count: Int) async throws {
        try AX.ensureTrusted()
        guard !pointerIsOverBar else { throw ToolError.failed("The pointer is over \(AppName.current)'s own bar") }
        try await click(at: cursor, button: button, count: count)
    }

    // MARK: Keyboard

    func type(_ text: String, canVerify: Bool = false) async throws {
        let startGeneration = generation
        try check(startGeneration)
        // Only batch when Typist can verify the field. Keep the conservative cadence
        // for terminals, secure fields and keystrokes that could submit a form.
        let fast = AppSettings.shared.actionSpeed == .fast
        let batch = fast && canVerify ? 3 : 1
        let spacing: Duration = .milliseconds(batch > 1 ? 1 : fast ? 4 : 8)
        var sent = 0
        var remaining = text[...]
        while !remaining.isEmpty {
            try check(startGeneration)
            // Send the first packet immediately, without splitting the entire
            // string first. Keep composed characters together at packet edges.
            let chunk = Self.packet(remaining)
            remaining = remaining[chunk.endIndex...]
            let utf16 = Array(chunk.utf16)
            for keyDown in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown)
                e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                e?.flags = []   // or a ⌘ from the last shortcut, or one held at the Mac, would turn the text into a command
                post(e)
            }
            sent += 1
            if !remaining.isEmpty && sent.isMultiple(of: batch) { try await Task.sleep(for: spacing) }
        }
        try check(startGeneration)
    }

    /// Presses one key after the other: letters, or names such as "left" and "tab". Dates and lists on a page take only these, while text goes faster in packets.
    func tap(_ keys: [String]) async throws {
        let startGeneration = generation
        let spacing: Duration = AppSettings.shared.actionSpeed == .fast ? .milliseconds(4) : .milliseconds(8)
        for key in keys {
            try check(startGeneration)
            let name = key == " " ? "space" : key.lowercased(), text = key.count == 1 ? Array(key.utf16) : []
            for keyDown in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: name) ?? 0, keyDown: keyDown)
                if !text.isEmpty { e?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                e?.flags = name == "left" || name == "right" ? [.maskSecondaryFn, .maskNumericPad] : []   // as arrow keys have them, and nothing that is held at the Mac
                post(e)
            }
            try await Task.sleep(for: spacing)
        }
        try check(startGeneration)
    }

    /// What goes into one key event. macOS reportedly takes 20 UTF-16 units and drops the rest, which ten letters and six emoji already exceed.
    nonisolated static func packet(_ text: Substring) -> Substring {
        var packet = text.prefix(16)
        while packet.utf16.count > 20, packet.count > 1 { packet = packet.dropLast() }
        return packet
    }

    /// Presses a combo like "cmd+shift+t", "return", "escape", "f5".
    func press(_ combo: String) throws {
        try check(generation)
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let code = KeyCodes.code(for: keyName) else {
            throw ToolError.invalid("Unknown key in '\(combo)'")
        }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            guard let f = KeyCodes.modifier(mod) else { throw ToolError.invalid("Unknown modifier '\(mod)'") }
            flags.insert(f)
        }
        press(code: code, flags: flags)
    }

    /// A tap of the right ⌘ key on its own, which other apps use as a shortcut.
    func tapRightCommand() {
        let rightCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)   // NX_DEVICERCMDKEYMASK
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 54, keyDown: down)
            e?.type = .flagsChanged
            e?.flags = down ? rightCommand : []
            post(e)
        }
    }

    /// Posts one key with explicit flags (e.g. arrows need .maskSecondaryFn/.maskNumericPad for Space switching).
    func press(code: CGKeyCode, flags: CGEventFlags) {
        for keyDown in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: keyDown)
            e?.flags = flags
            post(e)
        }
    }
}

enum KeyCodes {
    static func modifier(_ s: String) -> CGEventFlags? {
        switch s {
        case "cmd", "command", "super", "meta": .maskCommand
        case "shift": .maskShift
        case "alt", "option", "opt": .maskAlternate
        case "ctrl", "control": .maskControl
        case "fn": .maskSecondaryFn
        default: nil
        }
    }

    static func code(for key: String) -> CGKeyCode? {
        if let c = named[key.replacingOccurrences(of: "_", with: "")] { return c }   // Claude writes Page_Down too
        if key.count == 1, let c = chars[Character(key)] { return c }
        return nil
    }

    private static let named: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    private static let chars: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]
}

extension String {
    func chunked(_ size: Int) -> [String] {
        var out: [String] = [], cur = ""
        for ch in self {
            cur.append(ch)
            if cur.count >= size { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
