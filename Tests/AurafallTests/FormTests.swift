import AppKit
import Testing
import WebKit
@testable import Aurafall

/// A form on a page, with a clock of its own. In Chrome the tab key also stops at a date's calendar, at checkboxes and at buttons.
@MainActor private final class PretendForm {
    enum Field {
        /// Goes on by itself once it has as many characters as fit.
        case text(String = "", fits: Int = .max)
        case date([String] = ["", "", ""])
        case list([String], chosen: Int = 0)
        case other(String)
        /// The browser's own, behind the end of the page.
        case address(String = "")
    }
    var fields: [Field]
    private(set) var at = 0, part = 0
    /// Where nothing on the screen can be recognised again.
    var forgets = false
    var keys: [String] = [], sent: [String] = [], menus = 0
    var onKey: (String) -> Void = { _ in }
    private let browser: Browser
    private var time = Date(timeIntervalSince1970: 0), looks = 0, isFresh = true, begun = ""
    private var shown = TypingBox(), coming: [(at: Date, box: TypingBox)] = []

    init(in browser: Browser = .chrome, _ fields: [Field]) {
        (self.browser, self.fields) = (browser, fields)
        shown = box
    }

    var values: [String] {
        fields.map {
            switch $0 {
            case .text(let text, _), .address(let text): text
            case .date(let parts): parts.joined(separator: "/")
            case .list(let entries, let chosen): entries[chosen]
            case .other: "-"
            }
        }
    }

    private var box: TypingBox {
        func place(_ number: Int) -> TypingBox.Place { .init(element: number as NSNumber) }
        var box = TypingBox(kind: .page, app: browser.rawValue, role: "AXWebArea", isWeb: true, field: place(at * 10), part: place(at * 10 + part), isOnPage: true)
        guard at < fields.count else { return box }
        switch fields[at] {
        case .text(let text, _): (box.kind, box.role, box.value) = (.text, kAXTextFieldRole, text)
        case .address(let text): (box.kind, box.role, box.value, box.isOnPage) = (.text, kAXTextFieldRole, text, false)
        case .list(let entries, let chosen): (box.kind, box.role, box.value) = (.list, kAXPopUpButtonRole, entries[chosen])
        case .other(let role): box.role = role
        case .date where part == 3: box.role = kAXPopUpButtonRole   // the calendar
        case .date(let parts):
            let isFull = parts.allSatisfy { !$0.isEmpty }
            (box.kind, box.role) = (.date, "AXIncrementor")
            box.value = browser == .safari ? nil : isFull ? String(format: "%04d-%02d-%02d", Int(parts[2])!, Int(parts[0])!, Int(parts[1])!) : ""
        }
        return box
    }

    private func go(to field: Int, _ part: Int = 0) { (at, self.part, isFresh, begun) = (field, part, true, "") }
    func click(_ field: Int, _ part: Int = 0) {
        go(to: field, part)
        (shown, coming) = (box, [])
    }

    private func press(_ key: String) {
        keys.append(key)
        defer { onKey(key) }
        guard at < fields.count else { return }
        if key == "tab" {
            if case .date = fields[at], part < (browser == .safari ? 2 : 3) { return go(to: at, part + 1) }
            go(to: at + 1)
            while browser == .safari, at < fields.count, case .other = fields[at] { go(to: at + 1) }
            return
        }
        switch fields[at] {
        case .date(var parts):
            if key == "left" { return go(to: at, max(part - 1, 0)) }
            if key == "right" { return go(to: at, min(part + 1, 2)) }
            guard part < 3, Int(key) != nil else { return }
            parts[part] = (isFresh ? "" : parts[part]) + key
            fields[at] = .date(parts)
            isFresh = false
            if browser == .chrome, part < 2, parts[part].count == 2 { go(to: at, part + 1) }
        case .list(let entries, _):
            if key == " ", browser == .safari { return menus += 1 }
            begun += key.lowercased()
            if let i = entries.firstIndex(where: { $0.lowercased().hasPrefix(begun) }) { fields[at] = .list(entries, chosen: i) }
        case .text, .address: if key.count == 1 { write(key) }
        case .other: break
        }
    }

    /// As events with several letters do, it reaches only boxes for text.
    private func write(_ text: String) {
        switch fields[at] {
        case .text(let old, let fits):
            fields[at] = .text(old + text, fits: fits)
            if (old + text).count >= fits { go(to: at + 1) }
        case .address(let old): fields[at] = .address(old + text)
        default: break
        }
    }

    var typist: Typist {
        var t = Typist()
        t.now = { [unowned self] in time }
        t.pause = { [unowned self] in time += $0 }
        t.look = { [unowned self] in
            time += 0.002
            while let next = coming.first, next.at <= time { (shown, _) = (next.box, coming.removeFirst()) }
            guard forgets else { return shown }
            looks += 1
            var box = shown
            (box.field, box.part) = (.init(element: -looks as NSNumber), .init(element: -looks as NSNumber))
            return box
        }
        // The page needs a moment until it says what came of a key.
        t.tap = { [unowned self] in for key in $0 { press(key); coming.append((time + 0.03, box)) } }
        t.send = { [unowned self] in sent.append($0); write($0); coming.append((time + 0.03, box)) }
        t.selectAll = { Issue.record("nothing has to be put right here") }
        t.note = { _, _ in }
        return t
    }
}

/// A page in Safari's own engine, in a window that nobody sees. It gets the very keys that Safari would get.
@MainActor private final class RealPage {
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
    private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 800, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
    private var tabs = 0

    init(_ form: String) async throws {
        _ = NSApplication.shared
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        web.loadHTMLString("<!doctype html><html><body>\(form)</body></html>", baseURL: nil)
        repeat { try await Task.sleep(for: .milliseconds(20)) } while web.isLoading
        window.makeFirstResponder(web)
    }

    func ask(_ script: String) async -> String { (try? await web.evaluateJavaScript(script)) as? String ?? "" }
    func click(_ id: String) async { _ = await ask("\(id).focus(); ''") }
    func values() async -> [String] { await ask("[...document.querySelectorAll('input,select')].map(e => e.type == 'checkbox' ? '-' : e.value).join('|')").components(separatedBy: "|") }
    func close() { window.close() }

    private func look() async -> TypingBox {
        try? await Task.sleep(for: .milliseconds(25))   // for the page to take what was just pressed
        let now = await ask("(e => [[...document.querySelectorAll('input,select')].indexOf(e), e.type, e.selectedOptions ? e.selectedOptions[0].text : e.value].join('|'))(document.activeElement)").components(separatedBy: "|")
        var box = TypingBox(kind: .page, app: Browser.safari.rawValue, role: "AXWebArea", isWeb: true, field: .init(element: now[0] as NSString), part: .init(element: "\(now[0]) \(tabs)" as NSString), isOnPage: true)
        guard now[0] != "-1" else { return box }
        switch now[1] {
        case "select-one": (box.kind, box.role, box.value) = (.list, kAXPopUpButtonRole, now[2])
        case "date", "time", "datetime-local": (box.kind, box.role, box.value) = (.date, "AXIncrementor", nil)
        case "checkbox": box.role = kAXCheckBoxRole
        default: (box.kind, box.role, box.value) = (.text, kAXTextFieldRole, now[2])
        }
        return box
    }

    var typist: Typist {
        let control = ComputerControl { [unowned self] event in
            event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)   // macOS adds it on the way, and a list goes by it
            guard let key = NSEvent(cgEvent: event) else { return }
            if key.type == .keyUp { return web.keyUp(with: key) }
            if key.keyCode == 48 { tabs += 1 }
            web.keyDown(with: key)
        }
        var t = Typist()
        t.look = { [unowned self] in await look() }
        t.send = { try await control.type($0) }
        t.tap = { try await control.tap($0) }
        t.note = { _, _ in }
        return t
    }
}

@MainActor private func failure(_ work: @MainActor () async throws -> Typist.Outcome) async -> String? {
    do { _ = try await work(); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
}

extension SharedAgentTests {
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func aFormIsFilledInOneGo(in browser: Browser) async throws {
        Typist.refused = nil
        let degrees = ["Choose one", "High school", "Bachelor's degree", "Master's degree"]
        let form = PretendForm(in: browser, [.text(), .text(), .list(degrees), .other(kAXCheckBoxRole), .other(kAXRadioButtonRole), .date(), .text(), .other(kAXButtonRole), .address()])
        let outcome = try await form.typist.fill("Owen\tMartin\tBachelor's degree\t03/15/2027\t(555) 010-0199")
        #expect(form.values == ["Owen", "Martin", "Bachelor's degree", "-", "-", "03/15/2027", "(555) 010-0199", "-", ""])
        #expect(outcome == (browser == .safari ? .unchecked : .arrived) && form.sent == ["Owen", "Martin"] && form.menus == 0)   // Safari doesn't say what is in a date
        // The click may have landed in any part of a date, and what is in it may have to be changed.
        form.click(5, 2)
        _ = try await form.typist.fill("1/5/2028")
        #expect(form.values[5] == "1/5/2028")
    }

    /// What has nothing between its tabs is left as it is, and a tab at the end only leads on.
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func blankEntriesLeaveTheirFieldAsItIs(in browser: Browser) async throws {
        Typist.refused = nil
        let form = PretendForm(in: browser, [.text(), .text("as before"), .list(["Yes", "No"]), .other(kAXCheckBoxRole), .date(), .text(), .text()])
        _ = try await form.typist.fill("Owen\t\t\t\tthe end\t")
        #expect(form.values == ["Owen", "as before", "Yes", "-", "//", "the end", ""] && form.at == 6)
    }

    /// Some pages lead on by themselves once a field is full, so another tab would leave one out.
    @MainActor @Test func aPageMayGoOnByItself() async throws {
        Typist.refused = nil
        let phone = PretendForm([.text(fits: 3), .text(fits: 3), .text(fits: 4), .text()])
        _ = try await phone.typist.fill("555\t010\t0199\tOwen")
        #expect(phone.values == ["555", "010", "0199", "Owen"] && !phone.keys.contains("tab"))
        // One box for every digit of a code: it takes them only one by one.
        let code = PretendForm([.text(fits: 1), .text(fits: 1), .text(fits: 1), .text()])
        #expect(try await code.typist.fill("407\n") == .unchecked && code.values == ["4", "0", "7", ""] && code.sent.isEmpty && code.keys == ["4", "0", "7", "return"])
    }

    /// Nothing may end up in the browser's address bar, in the wrong field or twice in the same one.
    @MainActor @Test func aFormThatDoesNotFitStopsTheTyping() async throws {
        Typist.refused = nil
        let short = PretendForm([.text(), .other(kAXButtonRole), .address()])
        #expect(await failure { try await short.typist.fill("Owen\tsecret\n") }?.hasPrefix("1 of 2 entries are in so far. The tab key led to no other field") == true)
        #expect(short.values == ["Owen", "-", ""])

        let list = PretendForm([.text(), .list(["Choose one", "Master's degree"]), .text()])
        #expect(await failure { try await list.typist.fill("Owen\tDoctorate\tmore\n") }?.contains("The list now has \"Choose one\"") == true)
        #expect(list.values == ["Owen", "Choose one", ""] && !list.keys.contains("return"))

        // Leaving a date after its month would put the day into the next field.
        let date = PretendForm([.text(), .date(), .text()])
        #expect(await failure { try await date.typist.fill("Owen\t03\t15\t2027") }?.contains("this field takes a date") == true && date.values == ["Owen", "//", ""])
        date.click(1, 2)
        #expect(try await date.typist.fill("2027") == .unchecked && date.values[1] == "//2027")

        let blurred = PretendForm([.text(), .text()])
        blurred.forgets = true
        _ = try await blurred.typist.fill("Owen\tMartin")
        #expect(blurred.values == ["Owen", "Martin"])
    }

    @MainActor @Test func aListTakesTheBeginningOfAnEntry() async throws {
        Typist.refused = nil
        for (entry, shown) in [("Bachelor", "Bachelor's degree"), ("united states", "United States of America"), ("5", "5 years")] {
            let form = PretendForm([.list(["Choose one", shown])])
            #expect(try await form.typist.fill(entry) == .arrived && form.values == [shown])
        }
        for (entry, shown) in [("1", "10"), ("1", "1.5"), ("1", "1-3 years"), ("New York", "New Yorker")] {
            let form = PretendForm([.list(["Choose one", shown])])
            #expect(await failure { try await form.typist.fill(entry) }?.contains("The list now has \"\(shown)\"") == true)
        }
    }

    @MainActor @Test func stoppingEndsAForm() async {
        Typist.refused = nil
        let form = PretendForm([.text(), .text(), .text()])
        form.onKey = { if $0 == "tab" { ComputerControl.shared.interruptInput() } }
        #expect(await failure { try await form.typist.fill("Owen\tMartin\tmore") } == "CancellationError()" && form.values == ["Owen", "", ""])
    }

    /// A message goes into its box as it is, and never changes a list that happens to have the cursor.
    @MainActor @Test func messagesAreNoForms() async throws {
        Typist.refused = nil
        let form = PretendForm([.text(), .list(["All", "None"]), .date()])
        _ = try await form.typist.type("a\tb")
        #expect(form.values[0] == "a\tb" && form.keys.isEmpty)
        for field in 1...2 {
            Typist.refused = nil
            let other = PretendForm([form.fields[field]]), before = other.values
            #expect(await failure { try await other.typist.type("no") }?.hasPrefix("Nothing was typed") == true && other.values == before && other.sent.isEmpty)
        }
        Typist.refused = nil
    }

    @MainActor @Test func safariTakesAWholeForm() async throws {
        Typist.refused = nil
        let page = try await RealPage("""
            <input id=first><input><select><option value="">Choose one<option>High school<option>Bachelor's degree<option>Master's degree</select><input type=checkbox>
            <input type=date><input type=time><input type=datetime-local><input type=number><input inputmode=numeric><input value="as before"><input>
            """)
        defer { page.close() }
        await page.click("first")
        _ = try await page.typist.fill("Zoë\t이름\tBachelor's degree\t2027-03-15\t14:30\t2027-12-05 09:05\t12.5\t2020\t\tthe end")
        #expect(await page.values() == ["Zoë", "이름", "Bachelor's degree", "-", "2027-03-15", "14:30", "2027-12-05T09:05", "12.5", "2020", "as before", "the end"])
    }

    /// A box for every digit, and a page that goes on by itself.
    @MainActor @Test func safariTakesACode() async throws {
        Typist.refused = nil
        let page = try await RealPage((1...4).map { "<input id=d\($0) maxlength=1 oninput=\"this.nextElementSibling?.focus()\">" }.joined() + "<input>")
        defer { page.close() }
        await page.click("d1")
        _ = try await page.typist.fill("4071")
        #expect(await page.values() == ["4", "0", "7", "1", ""])
    }

    /// Dates and lists only take real keys, and whatever is held at the Mac must not make shortcuts of them.
    @MainActor @Test func singleKeysAreRealOnes() async throws {
        var events: [(code: Int64, text: String, flags: CGEventFlags)] = []
        let control = ComputerControl {
            var length = 0, text = [UniChar](repeating: 0, count: 4)
            $0.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &text)
            events.append(($0.getIntegerValueField(.keyboardEventKeycode), String(utf16CodeUnits: text, count: length), $0.flags))
        }
        try await control.tap(["left", "2", "B", " ", "tab"])
        let down = stride(from: 0, to: events.count, by: 2).map { events[$0] }
        #expect(events.count == 10 && down.map(\.code) == [123, 19, 11, 49, 48] && down[1...3].map(\.text) == ["2", "B", " "])
        #expect(events.allSatisfy { $0.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]) } && down[1...].allSatisfy { !$0.flags.contains(.maskSecondaryFn) })
    }
}

@Test func datesGoInAsTheirFieldShowsThem() throws {
    let us = Locale(identifier: "en_US"), germany = Locale(identifier: "de_DE"), china = Locale(identifier: "zh_CN")
    func parts(_ text: String, _ locale: Locale? = nil) -> [String]? { TypedDate(text, in: locale ?? us)?.parts }
    #expect(parts("03/15/2027") == ["03", "15", "2027"] && parts(" 3-5-2027\n") == ["3", "5", "2027"] && parts("03152027") == ["03", "15", "2027"] && parts("15.3.2027", germany) == ["15", "3", "2027"])
    #expect(parts("2027-03-15") == ["03", "15", "2027"] && parts("2027-03-15", germany) == ["15", "03", "2027"] && parts("20270315", china) == ["2027", "03", "15"])
    #expect(parts("10:30 AM") == ["10", "30", "A"] && parts("1030pm") == ["10", "30", "P"] && parts("9 a.m.") == ["9", "00", "A"] && parts("14:30") == ["2", "30", "P"] && parts("0:05") == ["12", "05", "A"])
    #expect(parts("2:05 pm", germany) == ["14", "05"] && parts("12:15 AM", germany) == ["0", "15"] && parts("2027") == ["2027"])
    #expect(parts("2027-03-15T14:30") == ["03", "15", "2027", "2", "30", "P"] && parts("03/15/2027, 10:30:00 AM") == ["03", "15", "2027", "10", "30", "A"])
    for text in ["", "March 15, 2027", "03/15/27", "next Monday", "25:00", "13:00 PM", "10:75", "3/2027", "03/15/2027 10"] { #expect(parts(text) == nil, "\(text)") }

    let both = try #require(TypedDate("03/15/2027 2:30 PM", in: us)), day = try #require(TypedDate("2027-03-05", in: us)), time = try #require(TypedDate("10:30", in: us))
    #expect(both.isShown(in: "2027-03-15T14:30") && !both.isShown(in: "2027-03-15T02:30") && !both.isShown(in: "2027-03-15") && !both.isShown(in: ""))
    #expect(day.isShown(in: "2027-03-05") && !day.isShown(in: "2027-05-03") && time.isShown(in: "10:30:00") && !time.isShown(in: "10:30:15"))
}
