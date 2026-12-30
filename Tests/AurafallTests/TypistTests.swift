import AppKit
import Testing
@testable import Aurafall

/// A text box that behaves as badly as real ones do, with a clock of its own.
@MainActor private final class PretendBox {
    var kind = TypingBox.Kind.text, value: String? = "", app = "com.google.Chrome", isWeb = true
    var time = Date(timeIntervalSince1970: 0), readyAt = 0.0, showsAfter = 0.05
    /// What becomes of each go at typing; nil: it arrives.
    var fates: [(String) -> String] = []
    /// Where the app shows nothing of what is in it.
    var isMute = false
    var sent: [String] = [], notes: [String] = [], selectedAll = 0
    private var coming: [(at: Date, value: String)] = []
    private var real = "", isSelected = false

    init(_ value: String? = "") { (self.value, real) = (value, value ?? "") }

    var typist: Typist {
        var t = Typist()
        t.now = { [unowned self] in time }
        t.pause = { [unowned self] in time += $0 }
        t.look = { [unowned self] in
            time += 0.002
            while let next = coming.first, next.at <= time { value = isMute ? value : next.value; coming.removeFirst() }
            let isReady = time.timeIntervalSince1970 >= readyAt
            return TypingBox(kind: isReady ? kind : .page, value: isReady ? value : nil, app: app, role: isReady ? "AXTextArea" : "AXWebArea", isWeb: isWeb)
        }
        t.send = { [unowned self] text in
            sent.append(text)
            let arrived = fates.isEmpty ? text : fates.removeFirst()(text)
            real = (isSelected ? "" : real) + arrived
            isSelected = false
            coming.append((time + showsAfter, real))
        }
        t.selectAll = { [unowned self] in selectedAll += 1; isSelected = true }
        t.note = { [unowned self] in notes.append($1) }
        return t
    }
}

@MainActor private func message(_ work: @MainActor () async throws -> Typist.Outcome) async -> String? {
    do { _ = try await work(); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
}

extension SharedAgentTests {
    /// A page can take a while until its box is there, and by then the user may have taken over.
    @MainActor @Test func nothingIsTypedOnceTheUserHasTakenOver() async {
        Typist.refused = nil
        let box = PretendBox()
        box.readyAt = 0.5
        var typist = box.typist
        let pause = typist.pause
        typist.pause = { try await pause($0); ComputerControl.shared.interruptInput() }
        #expect(await message { try await typist.type("hello") } == "CancellationError()" && box.sent.isEmpty)
    }

    @MainActor @Test func typingWaitsForTheBox() async throws {
        Typist.refused = nil
        let quick = PretendBox()
        #expect(try await quick.typist.type("Hello there") == .arrived)
        #expect(quick.time.timeIntervalSince1970 < 0.2 && quick.sent == ["Hello there"] && quick.notes.isEmpty)   // a box that is ready costs nothing

        let slow = PretendBox()
        slow.readyAt = 1.2
        #expect(try await slow.typist.type("Hello there") == .arrived)
        #expect(slow.sent == ["Hello there"] && slow.notes.first?.contains("ready after 1.") == true)

        // It never comes: nothing is typed, so no letter can be taken for a shortcut of the page.
        let never = PretendBox()
        never.readyAt = 1000
        let why = await message { try await never.typist.type("e#") }
        #expect(why?.contains("Nothing was typed") == true && never.sent.isEmpty && never.time.timeIntervalSince1970 < 3)
        // Asked again, it types: some pages take keys without a box, and a few don't tell of theirs.
        #expect(try await never.typist.type("crane") == .unchecked)
        #expect(never.sent == ["crane"] && Typist.refused == nil)
        _ = await message { try await never.typist.type("slate") }
        never.time += 120
        #expect(await message { try await never.typist.type("slate") }?.contains("Nothing was typed") == true)   // that was long ago
        Typist.refused = nil
    }

    @MainActor @Test func typingWorksAsBeforeWhereNothingCanBeRead() async throws {
        Typist.refused = nil
        for (kind, value, limit) in [(TypingBox.Kind.silent, nil as String?, 0.05), (.other, nil, 0.5), (.text, nil, 0.05)] {   // a terminal, Calculator, a box that doesn't tell
            let box = PretendBox()
            (box.kind, box.value, box.isWeb) = (kind, value, false)
            #expect(try await box.typist.type("12*30=") == .unchecked, "\(kind)")
            #expect(box.sent == ["12*30="] && box.time.timeIntervalSince1970 < limit, "\(kind)")
        }
        let enter = PretendBox()   // Return sends it, and the box is empty again
        enter.fates = [{ _ in "" }]
        #expect(try await enter.typist.type("Hi\n") == .unchecked && enter.sent == ["Hi\n"])
    }

    @MainActor @Test func onlyWhatIsMissingIsTypedAgain() async throws {
        Typist.refused = nil
        let text = "Hello Sam, are we still on for dinner tomorrow?"
        let end = PretendBox()
        end.fates = [{ String($0.prefix(16)) }]
        #expect(try await end.typist.type(text) == .arrived)
        #expect(end.value == text && end.sent == [text, String(text.dropFirst(16))] && end.selectedAll == 0)

        // The beginning is missing, as when a ⌘ was still down: in an empty box all of it is typed anew.
        let start = PretendBox()
        start.fates = [{ String($0.dropFirst(16)) }]
        #expect(try await start.typist.type(text) == .arrived && start.value == text && start.selectedAll == 1)

        // Next to words of the user's own nothing is selected or replaced, so Claude has to look.
        let draft = PretendBox("Dear all, ")
        draft.fates = [{ String($0.dropFirst(16)) }]
        #expect(try await draft.typist.type(text) == .doubtful && draft.selectedAll == 0 && draft.sent.count == 1)
        let more = PretendBox("Dear all, ")
        more.fates = [{ String($0.prefix(20)) }]
        #expect(try await more.typist.type(text) == .arrived && more.value == "Dear all, " + text)

        // It is told if that doesn't help either, after one more go at most.
        let broken = PretendBox()
        broken.fates = [{ String($0.prefix(16)) }, { _ in "" }]
        #expect(await message { try await broken.typist.type(text) }?.contains("didn't arrive properly") == true && broken.sent.count == 2)
        // A slow page isn't a broken one, and gets nothing twice.
        let slow = PretendBox()
        slow.showsAfter = 1.3
        #expect(try await slow.typist.type(text) == .arrived && slow.sent.count == 1)
    }

    @MainActor @Test func whatDoesntShowIsNeverTypedTwice() async throws {
        Typist.refused = nil
        let page = PretendBox()
        page.fates = [{ _ in "" }]
        #expect(await message { try await page.typist.type("Hello") }?.contains("probably went nowhere") == true && page.sent == ["Hello"])
        // An app may show nothing although the text is there. Then only the screen can tell.
        let mute = PretendBox()
        (mute.isMute, mute.isWeb, mute.app) = (true, false, "com.tencent.xinWeChat")
        #expect(try await mute.typist.type("Hello") == .doubtful && mute.sent == ["Hello"])
        let list = PretendBox()
        list.fates = [{ _ in "1. one" }]
        #expect(try await list.typist.type("one\ntwo") != .doubtful && list.sent.count == 1)   // several lines are left alone
        let cut = PretendBox()
        cut.fates = [{ _ in "one" }]
        #expect(try await cut.typist.type("one\ntwo") == .doubtful && cut.sent.count == 1)   // but it is told if a part of them is missing
        // Some boxes make a bubble of each name, and a picture of ":tada:".
        for (text, shown) in [("anna@example.com, ben@example.com", "ben@example.com"), ("Well done :tada:", "Well done 🎉")] {
            let box = PretendBox()
            box.fates = [{ _ in shown }]
            #expect(try await box.typist.type(text) == .doubtful && box.sent == [text] && box.selectedAll == 0, "\(text)")
        }
    }

    @MainActor @Test func theLogNeverHasTheText() async throws {
        Typist.refused = nil
        for fate in [{ String($0.prefix(16)) }, { String($0.dropFirst(16)) }, { _ in "" }] as [(String) -> String] {
            let box = PretendBox()
            box.fates = [fate]
            _ = await message { try await box.typist.type("Secret plans for the birthday party") }
            #expect(!box.notes.isEmpty && !box.notes.contains { $0.localizedCaseInsensitiveContains("secret") || $0.localizedCaseInsensitiveContains("birthday") }, "\(box.notes)")
        }
        let stopped = PretendBox()
        var typist = stopped.typist
        typist.send = { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) { try await typist.type("Hello") }
        #expect(stopped.notes == ["stopped before the end"])
    }

    /// Whatever keys are held, text is text.
    @MainActor @Test func typedTextCarriesNoModifiers() async throws {
        var flags: [UInt64] = []
        let control = ComputerControl { flags.append($0.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).rawValue) }
        try control.press("cmd+n")
        try await control.type("A longer text than one packet, i")
        #expect(flags.count == 6 && flags.prefix(2).allSatisfy { $0 == CGEventFlags.maskCommand.rawValue } && flags.dropFirst(2).allSatisfy { $0 == 0 })
    }
}

@Test func whatTheBoxMakesOfTheTextIsUnderstood() {
    func state(_ typed: String, _ before: String, _ after: String) -> TypedText.State { TypedText.state(of: typed, before: before, after: after) }
    #expect(state("Hello", "", "Hello") == .arrived && state("Hello", "Hello", "HelloHello") == .arrived && state("Hello", "Hello", "Hello") == .other)
    #expect(state("it's \"fine\" - really", "", "It’s “fine” – really") == .arrived)   // quotes, dashes and capitals of the app's own
    #expect(state("5551234567", "", "(555) 123-4567") == .arrived && state("明天见 Sam", "", "明天见 Sam\n") == .arrived)
    #expect(state("🎉🎉", "", "🎉🎉") == .arrived && state("🎉", "", "") == .nothing && state("Hello", "Message…", "Hello") == .arrived)
    #expect(state("Hello Sam", "", "Hello") == .missing(" Sam") && state("Hello Sam", "", "Hello ") == .missing("Sam") && state("Hello Sam", "", "Hello\u{A0}") == .missing("Sam"))
    #expect(state("Hello Sam", "Dear  all", "Dear Hello all") == .missing(" Sam") || state("Hello Sam", "Dear  all", "Dear Hello all") == .missing("Sam"))
    #expect(state("Hello Sam", "", "Sam") == .gaps && state("Hello Sam", "", "Bonjour") == .other && state("Hello Sam", "a draft", "") == .other)
    #expect(TypedText.added(from: "ab", to: "aXb") == "X" && TypedText.added(from: "ab", to: "cd") == nil)
}

@Test func anotherNumberIsNotTheSameEntry() {
    for (typed, shown) in [("5551234567", "(555) 123-4567"), ("5551234567", "+1 555 123 4567"), ("1430", "14:30"), ("12.50", "$12.50"), ("1250", "1,250"), ("ada lovelace", "Ada Lovelace"),
                           ("4111111111111111", "4111 1111 1111 1111"), ("+1 555 123 4567", "+1 (555) 123-4567"), ("12302026", "12/30/2026"), ("-50", "−50"), ("-50", "-$50.00"), ("1250", "$1,250.00"), ("1200", "1 200,00 €"), ("Room 5 - it's upstairs", "Room 5 – it’s upstairs")] { #expect(TypedText.isSame(typed, shown), "\(typed) as \(shown)") }
    // Some pages count in cents.
    for (typed, shown) in [("12.50", "1250"), ("12.50", "1,250"), ("1250", "12.50"), ("1200", "12.00"), ("12.00", "1200"), ("50", "5000"), ("5", "15"), ("Sam", "Dear Sam"), ("Hello", "")] { #expect(!TypedText.isSame(typed, shown), "\(typed) as \(shown)") }
    // Others fill their own pattern from the left, or leave out what they don't know.
    for (typed, shown) in [("1/12/2026", "11/22/026"), ("9:30", "93:0"), ("-50", "50"), ("1.250", "1250"), ("first_last", "firstlast"), ("first_last", "first last"), ("+1 555 123 4567", "555 123 4567"), ("5551234567", "15551234567"), ("a - b", "a b")] { #expect(!TypedText.isSame(typed, shown), "\(typed) as \(shown)") }
    for (typed, shown) in [("1/12/2026", "11/22/026"), ("9:30", "93:0"), ("-50", "50"), ("1200", "12.00"), ("12.00", "1200")] { #expect(TypedText.state(of: typed, before: "", after: shown) == .other, "\(typed) as \(shown)") }
    for (typed, before, after) in [("-50", "Total: ", "Total: -50"), ("Room 5 - upstairs", "", "Room 5 – upstairs"), ("- 5 eggs", "", "– 5 eggs"), ("1/12/2026", "Due ", "Due 1/12/2026"), ("1122026", "", "11/22/026")] { #expect(TypedText.state(of: typed, before: before, after: after) == .arrived, "\(typed) as \(after)") }
    #expect(TypedText.state(of: "12.50", before: "", after: "1250") == .other && TypedText.state(of: "1250", before: "", after: "$1,250.00") == .arrived)
}

@Test func whatABoxTurnsIntoSomethingElseIsKnown() {
    for (typed, shown) in [("Anna, Ben", "Ben"), ("a@example.com; b@example.com", "b@example.com"), ("Well done :tada:", "Well done 🎉"), (":+1: thanks", "👍 thanks")] { #expect(TypedText.isConverted(typed, to: shown), "\(typed)") }
    for (typed, shown) in [("Hello, Sam", "Hello"), ("Hello, Sam", ""), ("at 10:30: lunch", "at 10"), ("Dear Sam", "Dear")] { #expect(!TypedText.isConverted(typed, to: shown), "\(typed)") }
}

@MainActor @Test func pagesThatDrawTheirTextAreLeftAlone() {
    for url in ["https://docs.google.com/document/d/1", "https://docs.google.com/spreadsheets/d/1/edit", "https://www.figma.com/file/1"] { #expect(Typist.isDrawn(URL(string: url))) }
    for url in ["https://www.instagram.com/direct/t/1", "https://notdocs.google.com.example.org", "https://google.com", "https://docs.google.com/forms/d/e/1/viewform", "https://forms.office.com/r/1"] { #expect(!Typist.isDrawn(URL(string: url))) }
    #expect(!Typist.isDrawn(nil))
}
