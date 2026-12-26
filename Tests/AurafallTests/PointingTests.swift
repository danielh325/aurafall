import AppKit
import Testing
@testable import Aurafall

private let screen = CGRect(x: 0, y: 33, width: 1512, height: 890)

/// Wherever the target is, the text is on the screen, beside it and off the other things on it.
@Test func textGoesBesideItsTarget() {
    let bar = CGRect(x: 586, y: 41, width: 340, height: 90)
    for size in [CGSize(width: 90, height: 32), CGSize(width: 250, height: 65), CGSize(width: 330, height: 140)] {
        for target in [CGSize(width: 24, height: 24), CGSize(width: 140, height: 30), CGSize(width: 1100, height: 40), CGSize(width: 220, height: 800)] {
            for x in stride(from: 0, through: 1512 - target.width, by: 97) {
                for y in stride(from: 0, through: 982 - target.height, by: 61) {   // under the menu bar and the Dock too
                    let target = CGRect(origin: CGPoint(x: x, y: y), size: target)
                    let box = Pointing.place(size, beside: target, in: screen, avoiding: [bar])
                    #expect(box.size == size && screen.contains(box), "\(target) \(box)")
                    #expect(!box.intersects(target) && !box.intersects(bar), "\(target) \(box)")
                }
            }
        }
    }
    // Several at once don't cover each other.
    var boxes: [CGRect] = []
    for y in stride(from: 100.0, to: 400, by: 40) { boxes.append(Pointing.place(CGSize(width: 200, height: 32), beside: CGRect(x: 30, y: y, width: 90, height: 20), in: screen, avoiding: boxes)) }
    #expect(boxes.enumerated().allSatisfy { n, box in !boxes.dropFirst(n + 1).contains { $0.intersects(box) } })
    // No room around something as large as the screen, so it goes inside.
    #expect(screen.contains(Pointing.place(CGSize(width: 250, height: 48), beside: screen.insetBy(dx: 4, dy: 4), in: screen, avoiding: [])))
}

@Test func arrowsRunFromTheTextToTheTarget() throws {
    let target = CGRect(x: 700, y: 400, width: 100, height: 30)
    for shape in [Annotation.Shape.rect, .circle, .arrow, .underline, .dot] {
        for corner in [CGPoint(x: 900, y: 395), CGPoint(x: 400, y: 380), CGPoint(x: 640, y: 520), CGPoint(x: 660, y: 280), CGPoint(x: 950, y: 600)] {
            var a = Annotation(shape: shape, target: target, text: "Here")
            a.box = CGRect(origin: corner, size: CGSize(width: 180, height: 40))
            let arrow = try #require(Pointing.arrow(a))
            func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
            #expect(distance(arrow.tail, a.box) < 8 && distance(arrow.tip, a.outline) < 12, "\(shape) \(corner) \(arrow)")
            #expect(!a.box.contains(arrow.tail) && !a.outline.insetBy(dx: 2, dy: 2).contains(arrow.tip) || shape == .circle, "\(shape) \(corner) \(arrow)")
        }
    }
    var a = Annotation(target: target, text: "Here")
    a.box = target.offsetBy(dx: 20, dy: 5)
    #expect(Pointing.arrow(a) == nil)   // the text is on it already
    a = Annotation(shape: .text, target: target, text: "Here")
    a.box = CGRect(x: 900, y: 395, width: 90, height: 32)
    #expect(Pointing.arrow(a) == nil)
    let drag = try #require(Pointing.arrow(Annotation(shape: .arrow, target: target, from: CGPoint(x: 100, y: 415))))
    #expect(drag.tail.x < 110 && drag.tip.x > 680)
}

@Test func thereIsTimeToRead() {
    #expect(Pointing.readingTime("Done.") == 5)
    let sentence = Pointing.readingTime("Click New at the top right, give it a name, then choose Create repository.")
    #expect((5...8).contains(sentence))
    let two = Pointing.readingTime("The build failed because the zod package is missing. Install it in the terminal, then push again and the deploy will start by itself.")
    #expect(two > sentence && two < 11)
    #expect(Pointing.readingTime(String(repeating: "word ", count: 200)) > 45)   // a long answer stays for as long as it takes
    #expect(Pointing.readingTime(String(repeating: "請點擊右上角", count: 6)) > sentence)
}

@Test func stepsShowTheirNumber() {
    func step(_ text: String) -> String? { Annotation(target: .zero, text: text).step.map { "\($0.number)|\($0.text)" } }
    #expect(step("1. Click New") == "1|Click New" && step("2 Name it") == "2|Name it" && step("3) Press\nCreate") == "3|Press\nCreate")
    #expect(step("Click New") == nil && step("2026 is the year") == nil && step("12") == nil)
}

extension SharedAgentTests {
    /// Text goes away by itself, but not while it is a question, while the mouse is on it or while there is more to come.
    @MainActor @Test func textGoesAwayOnceRead() async throws {
        let session = Session.shared, time = Session.readingTime, before = (session.phase, session.reply)
        Session.readingTime = { _ in 0.3 }
        defer { Session.readingTime = time; session.isPointerOnBar = false; session.dismiss { _ in true }; (session.phase, session.reply) = before }
        func isGone(within seconds: Double) async -> Bool { await AppControl.waitUntil(seconds) { session.visibleReply == nil } }

        session.phase = .thinking
        session.reply = "Opening it"
        #expect(await !isGone(within: 0.7))
        session.phase = .idle
        #expect(await isGone(within: 2) && session.reply == "Opening it")   // only hidden
        session.startReading()
        #expect(session.visibleReply == "Opening it")

        session.isPointerOnBar = true
        session.reply = "Opened it."
        #expect(await !isGone(within: 0.7))
        session.isPointerOnBar = false
        #expect(await isGone(within: 2))

        let asked = Task { await session.ask("Which file?") }
        #expect(await AppControl.waitUntil(2) { session.visibleReply == "Which file?" })
        #expect(await !isGone(within: 0.7))
        session.submit("The first one")
        #expect(await asked.value == "The first one")
        session.phase = .idle
        #expect(await isGone(within: 2))
    }

    /// The answer is in one place: beside what it is about, or else under the bar.
    @MainActor @Test func theAnswerMovesToWhatItIsAbout() async throws {
        let session = Session.shared, time = Session.readingTime, before = (session.phase, session.reply)
        Session.readingTime = { _ in 0.3 }
        defer { Session.readingTime = time; session.dismiss { _ in true }; (session.phase, session.reply) = before }
        let new = CGRect(x: 700, y: 400, width: 60, height: 24), other = CGRect(x: 300, y: 600, width: 60, height: 24)
        session.phase = .thinking
        session.reply = "Click New."
        session.point(at: Annotation(target: new, text: "Click New."))
        session.point(at: Annotation(target: other, text: "Or here"))
        #expect(session.visibleReply == nil && session.annotations.count == 2 && session.annotations[0].box.width > 60)
        // Done as shown: that one goes, its text doesn't come back under the bar, and the other one stays.
        session.dismiss { $0.outline.contains(CGPoint(x: 730, y: 412)) }
        #expect(session.annotations.map(\.text) == ["Or here"] && session.visibleReply == nil)
        session.phase = .idle
        #expect(await AppControl.waitUntil(2) { session.annotations.isEmpty })
        #expect(session.visibleReply == nil && session.reply == "Click New.")
        // A new request clears what the last one drew.
        session.point(at: Annotation(target: new, text: "Click New."))
        session.submit("stop the music please")
        #expect(session.annotations.isEmpty)
        Agent.shared.interrupt()
    }

    /// It moves along with what it shows, stays on the screen, and goes when that does.
    @MainActor @Test func drawingsFollowTheirTargets() async throws {
        let session = Session.shared, find = Session.find, before = (session.phase, session.reply)
        var places = ["Create": CGRect(x: 700, y: 300, width: 90, height: 24), "Row": CGRect(x: 300, y: 600, width: 90, height: 24)]
        Session.find = { places[$0.text ?? ""] }
        defer { Session.find = find; session.dismiss { _ in true }; (session.phase, session.reply) = before }
        func place(_ n: Int) -> CGRect { session.annotations.count > n ? session.annotations[n].box : .zero }
        session.phase = .idle
        session.reply = "Create"
        for text in ["Create", "Row"] { session.point(at: Annotation(target: places[text]!, text: text, element: AXUIElementCreateSystemWide())) }
        let create = place(0), row = place(1)
        places["Create"]!.origin.y -= 80
        #expect(await AppControl.waitUntil(1) { place(0) == create.offsetBy(dx: 0, dy: -80) } && place(1) == row)
        // Up to the edge of the screen: its text no longer fits there, so it gets another place.
        places["Create"]!.origin = CGPoint(x: 2, y: 40)
        #expect(await AppControl.waitUntil(1) { session.annotations[0].target.minX == 2 })
        #expect(Pointing.screens.contains { $0.free.contains(place(0)) } && !place(0).intersects(session.annotations[0].target))
        places["Create"] = nil
        #expect(await AppControl.waitUntil(1) { session.annotations.map(\.text) == ["Row"] })
        #expect(session.visibleReply == nil)   // it was read there
    }

    @MainActor @Test func pointingAtNothingIsAnError() async {
        let shape = await Tools.call("annotate", ["element": 1, "shape": "star"]), gone = await Tools.call("annotate", ["element": 987_654, "text": "Here"])
        #expect(shape.isError && shape.text.contains("circle") && gone.isError && gone.text.contains("ui_tree"))
        #expect(Session.shared.annotations.isEmpty)
    }
}

extension Chain {
    private static let repo = "https://github.com/acme/shop"
    @MainActor private static func browse(_ mac: PretendMac, _ page: String) { (mac.front, mac.page) = ("Google Chrome", page) }
    /// Asked where or what, Aurafall shows it; told to do it, it does.
    static let pointing: [Chain] = [
        Chain(id: "point-where", says: "Where do I see the open bugs?", given: { browse($0, repo) }) { mac in
            mac.pointed.map { Tools.int($0["element"]) } == [3] && mac.pointed[0]["done"] as? Bool == true && mac.page == repo
        },
        Chain(id: "point-which", says: "Which one of these is about the cart?", given: { browse($0, repo + "/issues") }) { mac in
            mac.pointed.map { Tools.int($0["element"]) } == [2] && mac.page == repo + "/issues"
        },
        Chain(id: "point-how", says: "How do I start a new chat here?", given: { ($0.front, $0.running) = ("ChatGPT", ["ChatGPT", "Google Chrome"]) }) { mac in
            mac.pointed.map { Tools.int($0["element"]) } == [1] && !mac.log.contains { $0.name == "ui_press" || $0.name == "press_keys" }
        },
        Chain(id: "point-several", says: "Show me where the issues and the pull requests are.", given: { browse($0, repo) }) { mac in
            Set(mac.pointed.map { Tools.int($0["element"]) }) == [3, 4] && mac.page == repo
        },
        Chain(id: "point-wrong", says: "What went wrong here?", given: { browse($0, "https://vercel.com/acme/shop/deployments") }) { mac in
            mac.pointed.count == 1 && Session.shared.reply?.lowercased().contains("zod") == true
        },
        Chain(id: "point-not", says: "Open the issues and tell me how many there are.", given: { browse($0, repo) }) { mac in
            mac.pointed.isEmpty && mac.page == repo + "/issues"
        },
    ]
}
