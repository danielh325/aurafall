import AppKit

/// "Click Save" without Claude: if just one thing in the window in front has that name, it is pressed at once.
/// Claude still does whatever could mean something else there, and whatever may send, pay, delete or allow something.
@MainActor enum PressByName {
    typealias Thing = PressWhenShown.Thing

    /// The window in front. Tests have a pretend one.
    struct Window {
        let app: @MainActor () -> pid_t?
        /// nil: it takes too long to say.
        let list: @MainActor () -> [Thing]?
        /// Whether it is in view with nothing over it.
        let shows: @MainActor (Thing) -> Bool
        let press: @MainActor (Thing) async throws -> Void
    }
    static let front = Window(app: { PressWhenShown.Window.inFront?.processIdentifier }, list: {
        guard Tools.standIn == nil, let app = PressWhenShown.Window.inFront else { return nil }
        return try? PressWhenShown.Window.things(in: app)
    }, shows: { $0.element.map(AXTree.isInReach) == true }, press: { try await PressWhenShown.Window.press($0, in: PressWhenShown.Window.inFront) })
    static var window = front

    private static var last: (said: String, app: pid_t, until: Date, thing: Thing?, mayGoOn: Bool)?

    /// What is meant, or nil if Claude had better look. `isSaying`: more may follow, as after "save" where there is "Save As…" too.
    static func find(_ said: String, isSaying: Bool = false) -> Thing? {
        guard !ways(said).isEmpty, let app = window.app() else { return nil }
        if last.map({ $0.said != said || $0.app != app || $0.until < Date() }) != false {
            let things = window.list(), thing = things.flatMap { self.thing(called: said, in: $0) }.flatMap { window.shows($0) ? $0 : nil }
            // It is asked for several times in one pause, and a slow app shouldn't hold that up each time.
            last = (said, app, Date() + (things == nil ? 5 : 0.5), thing, things.map { mayGoOn(said, in: $0) } == true)
        }
        return isSaying && last?.mayGoOn == true ? nil : last?.thing
    }

    static func press(_ said: String) async throws {
        guard let thing = find(said) else { throw ToolError.failed("There is no longer just one \"\(said)\" to press.") }
        last = nil
        do { try await window.press(thing) } catch let error as ToolError { throw ToolError.failed(error.message) }   // then Claude does it
    }

    // MARK: Which one

    static func thing(called said: String, in things: [Thing]) -> Thing? {
        for way in ways(said) {
            let names = Set(things.flatMap(PressWhenShown.names).filter { isCalled($0, way) })
            guard let name = names.first else { continue }
            // Mere words can only be pressed in a list, such as a sidebar.
            let found = PressWhenShown.match([name], in: things).filter { $0.info.actionable || isInList($0, things) }
            guard names.count == 1, found.count == 1, let thing = found.first, let frame = thing.info.frame, thing.info.enabled else { return nil }
            // The same words in a list may be meant instead. A file's name there is what stands in a field.
            let isInListToo = things.contains { other in
                other.id != thing.id && (PressWhenShown.names(of: other) + [PressWhenShown.plain(other.info.value)]).contains { isCalled($0, way) } && !isInside(other, frame) && isInList(other, things)
            }
            let isVague = PressWhenShown.names(of: thing).contains(where: PressWhenShown.vague.contains)
            return isInListToo || PressWhenShown.isRisky(PressWhenShown.plain(thing.label)) || isVague && PressWhenShown.isGrave(around: frame, things) ? nil : thing
        }
        return nil
    }

    /// The name as said, then without "button" or the like at the end. Words that only describe something, as in "the first link" or "the next tab", are no name.
    static func ways(_ said: String) -> [String] {
        var words = said.lowercased().split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }, ways: [String] = [], cut = ""
        repeat {
            let isOneOfMany = ["link", "tab", "icon"].contains(cut)
            if !words.allSatisfy({ describing.contains($0) || isOneOfMany && ["next", "previous", "new"].contains($0) }) { ways.append(words.joined(separator: " ")) }
            cut = ["button", "link", "tab", "icon", "now"].contains(words.last) ? words.removeLast() : ""
        } while !cut.isEmpty
        return ways
    }
    private static let describing = Set("""
        button link tab icon image picture photo video text field box page window row line one it this that on the here there \
        first second third last other top bottom left right middle big small red orange yellow green blue white black grey gray
        """.split(separator: " ").map(String.init))

    /// Nobody hears how a name is written: "log in" is "Login" and "wi-fi" is "WiFi". Nor does anybody say what is in brackets after it, as in "Inbox (3)".
    private static func isCalled(_ name: String, _ way: String) -> Bool {
        let said = letters(way)
        return !said.isEmpty && [name, name.replacingOccurrences(of: #"\s*\([^()]*\)$"#, with: "", options: .regularExpression)].contains { letters($0) == said || isAlmost($0, way) }
    }
    /// "Click new note" is often heard as "Click new notes". With another word beside it that is clear all the same, unlike "Download" and "Downloads".
    private static func isAlmost(_ name: String, _ way: String) -> Bool {
        let (written, said) = (name.split(separator: " ").map { letters(String($0)) }, way.split(separator: " ").map { letters(String($0)) })
        return said.count > 1 && written.count == said.count && zip(written, said).allSatisfy { $0 == $1 || $0 + "s" == $1 || $0 == $1 + "s" }
    }
    private static func letters(_ s: String) -> String {
        OpenView.plain(s.replacingOccurrences(of: "&", with: " and ")).replacingOccurrences(of: "okay", with: "ok")
    }

    private static func isInList(_ thing: Thing, _ things: [Thing]) -> Bool {
        things.contains { ["AXRow", "AXCell"].contains($0.info.role) && $0.info.enabled && isInside(thing, $0.info.frame ?? .null) }
    }
    /// Words often stick out a little.
    private static func isInside(_ thing: Thing, _ frame: CGRect) -> Bool { thing.info.frame.map { frame.contains($0.center) } == true }

    /// Whether something there has a longer name that begins with what was said.
    private static func mayGoOn(_ said: String, in things: [Thing]) -> Bool {
        let start = PressWhenShown.plain(said) + " "
        return things.contains { thing in
            PressWhenShown.names(of: thing).contains { $0.hasPrefix(start) && !isCalled($0, said) } && (thing.info.actionable || isInList(thing, things))
        }
    }
}
