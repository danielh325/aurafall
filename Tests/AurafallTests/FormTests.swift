import AVFoundation
import AppKit
import Testing
import WebKit
@testable import Aurafall

/// A form on a page, with a clock of its own. In Chrome the tab key also stops at a date's calendar, at checkboxes and at buttons.
@MainActor private final class PretendForm {
    enum Field {
        /// Goes on by itself once it has as many characters as fit. Some lose what was only typed as soon as they are left.
        case text(String = "", fits: Int = .max, isLost: Bool = false)
        /// Chrome tells 12.5 for "12.50".
        case number(String = "")
        /// Keeps to itself what is in it: a password or, with another role, a page that draws its text.
        case silent(String = "", role: String = TypingBox.password)
        case date([String] = ["", "", ""])
        /// With `isSent` every change sends the form off, and the page comes back with all that is in it.
        case list([String], chosen: Int = 0, isSent: Bool = false)
        case other(String)
        /// Greyed out.
        case off
        /// The browser's own, behind the end of the page.
        case address(String = "")
    }
    var fields: [Field]
    private(set) var at = 0, part = 0
    /// Where nothing on the screen can be recognised again, and where the browser doesn't say what has the cursor.
    var forgets = false, isMute = false
    /// A dialog, in which the tab key leads from the last field back to the first.
    var isDialog = false
    /// The menu of a list, which takes all keys.
    var isOpen = false
    var keys: [String] = [], sent: [String] = [], menus = 0
    var onKey: (String) -> Void = { _ in }
    private let browser: Browser
    private var time = Date(timeIntervalSince1970: 0), places: [Int] = [], page = 0
    private var isFresh = true, isSelected = false
    private var begun = "", repeated = "", lastLetter = Date(timeIntervalSince1970: -10)
    private var shown = TypingBox(), coming: [(at: Date, box: TypingBox)] = []

    init(in browser: Browser = .chrome, _ fields: [Field]) {
        (self.browser, self.fields) = (browser, fields)
        shown = box
    }

    var values: [String] {
        fields.map {
            switch $0 {
            case .text(let text, _, _), .number(let text), .silent(let text, _), .address(let text): text
            case .date(let parts): parts.joined(separator: "/")
            case .list(let entries, let chosen, _): entries[chosen]
            case .other, .off: "-"
            }
        }
    }

    private var box: TypingBox { box(at, part) }
    private func box(_ at: Int, _ part: Int) -> TypingBox {
        func place(_ number: Int) -> TypingBox.Place { .init(element: page * 10_000 + number as NSNumber) }
        var box = TypingBox(kind: .page, app: browser.rawValue, role: "AXWebArea", isWeb: true, field: place(at * 10), part: place(at * 10 + part), isOnPage: true)
        guard fields.indices.contains(at) else { return box }
        switch fields[at] {
        case .text(let text, _, _): (box.kind, box.role, box.value) = (.text, kAXTextFieldRole, text)
        case .number(let text): (box.kind, box.role, box.value) = (.text, "AXIncrementor", browser == .safari ? text : Double(text).map { ($0 as NSNumber).stringValue } ?? "")
        case .silent(_, let role): (box.kind, box.role) = (.silent, role)
        case .address(let text): (box.kind, box.role, box.value, box.isOnPage) = (.text, kAXTextFieldRole, text, false)
        case .list(let entries, let chosen, _): (box.kind, box.role, box.value) = (.list, kAXPopUpButtonRole, entries[chosen])
        case .other(let role): box.role = role
        case .off: break
        case .date where part == 3: box.role = kAXPopUpButtonRole   // the calendar
        case .date(let parts):
            let isFull = parts.allSatisfy { !$0.isEmpty }
            (box.kind, box.role) = (.date, "AXIncrementor")
            box.value = browser == .safari ? nil : isFull ? String(format: "%04d-%02d-%02d", Int(parts[2])!, Int(parts[0])!, Int(parts[1])!) : ""
        }
        return box
    }
    /// nil once the page has come anew.
    private func field(of box: TypingBox) -> Int? {
        var number = (box.field!.element as! NSNumber).intValue
        if number < 0 { number = places[-number - 1] }
        return number / 10_000 == page ? number % 10_000 / 10 : nil
    }

    private func go(to field: Int, _ part: Int = 0, isTab: Bool = false) {
        if field != at, fields.indices.contains(at), case .text(_, let fits, true) = fields[at] { fields[at] = .text(fits: fits, isLost: true) }
        (at, self.part, isFresh, isSelected, begun, repeated) = (field, part, true, isTab, "", "")
    }
    func click(_ field: Int, _ part: Int = 0) {
        go(to: field, part)
        (shown, coming) = (box, [])
    }

    private func press(_ key: String) {
        keys.append(key)
        defer { onKey(key) }
        if isOpen { return isOpen = key != "escape" }
        if key == "tab" {
            guard at < fields.count else { return }
            if at >= 0, case .date = fields[at], part < (browser == .safari ? 2 : 3) { return go(to: at, part + 1, isTab: true) }
            let next = fields.indices.first {
                switch fields[$0] {
                case .off: false
                case .other: $0 > at && browser != .safari
                default: $0 > at
                }
            }
            return go(to: next ?? (isDialog ? 0 : fields.count), isTab: true)
        }
        guard fields.indices.contains(at) else { return }
        switch fields[at] {
        case .date(var parts):
            if key == "left" { return go(to: at, max(part - 1, 0)) }
            if key == "right" { return go(to: at, min(part + 1, 2)) }
            guard part < 3, Int(key) != nil else { return }
            parts[part] = (isFresh ? "" : parts[part]) + key
            fields[at] = .date(parts)
            isFresh = false
            if browser == .chrome, part < 2, parts[part].count == 2 { go(to: at, part + 1) }
        case .list(let entries, let chosen, let isSent):
            if key == " ", browser == .safari { return menus += 1 }
            guard key.count == 1, let i = search(entries, from: chosen, for: key.lowercased()), i != chosen else { return }
            fields[at] = .list(entries, chosen: i, isSent: isSent)
            if isSent {
                page += 1
                go(to: -1)
            }
        case .text, .number, .silent, .address: if key.count == 1 { write(key) }
        case .other, .off: break
        }
    }

    /// As both browsers do it: letters typed within a second are the beginning of an entry, but the same one again asks for the next that begins with it.
    private func search(_ entries: [String], from chosen: Int, for letter: String) -> Int? {
        if time.timeIntervalSince(lastLetter) > 1 { begun = "" }
        lastLetter = time
        begun += letter
        let isAgain = letter == repeated, wanted = isAgain ? letter : begun, start = isAgain || begun.count == 1 ? 1 : 0
        repeated = isAgain || begun.count == 1 ? letter : ""
        return entries.indices.map { (chosen + start + $0) % entries.count }.first { entries[$0].lowercased().hasPrefix(wanted) }
    }

    /// As events with several letters do, it reaches only boxes for text. The tab key has selected what is in them, a click hasn't.
    private func write(_ text: String) {
        guard !isOpen, fields.indices.contains(at) else { return }
        func new(_ old: String) -> String { (isSelected ? "" : old) + text }
        defer { isSelected = false }
        switch fields[at] {
        case .text(let old, let fits, let isLost):
            let all = new(old)
            fields[at] = .text(all, fits: fits, isLost: isLost)
            if all.count >= fits { go(to: at + 1) }
        case .number(let old): fields[at] = .number(new(old))
        case .silent(let old, let role): fields[at] = .silent(new(old), role: role)
        case .address(let old): fields[at] = .address(new(old))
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
            if isMute { return TypingBox(app: browser.rawValue, isWeb: true) }
            guard forgets else { return shown }
            places.append((shown.field!.element as! NSNumber).intValue)
            var box = shown
            (box.field, box.part) = (.init(element: -places.count as NSNumber), .init(element: -places.count as NSNumber))
            return box
        }
        // The page needs a moment until it says what came of a key.
        t.tap = { [unowned self] in for key in $0 { press(key); coming.append((time + 0.03, box)) } }
        t.send = { [unowned self] in sent.append($0); write($0); coming.append((time + 0.03, box)) }
        t.selectAll = { Issue.record("nothing has to be put right here") }
        t.note = { _, _ in }
        t.read = { [unowned self] in field(of: $0).map { ("Field \($0 + 1)", box($0, 0).value) } }
        t.passedOver = { [unowned self] from, to in
            guard let a = field(of: from), let b = field(of: to), a < b else { return nil }
            return (a + 1..<b).first {
                switch fields[$0] {
                case .off, .other(kAXPopUpButtonRole): true
                default: false
                }
            }.map { "Field \($0 + 1)" }
        }
        t.hasMenu = { [unowned self] in isOpen }
        return t
    }
}

/// A page in Safari's own engine, in a window that nobody sees. It gets the very keys that Safari would get.
@MainActor private final class RealPage {
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
    private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 800, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
    private var tabs = 0

    init(_ form: String, baseURL: URL? = nil) async throws {
        _ = NSApplication.shared
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        if baseURL != nil {
            // The offscreen test window has no active tab. Simulate one for the HTTP form fixtures.
            web.configuration.userContentController.addUserScript(WKUserScript(
                source: "Object.defineProperty(document, 'hidden', {value:false})",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        web.loadHTMLString("<!doctype html><html><body>\(form)</body></html>", baseURL: baseURL)
        repeat { try await Task.sleep(for: .milliseconds(20)) } while web.isLoading
        window.makeFirstResponder(web)
    }

    func ask(_ script: String) async -> String { (try? await web.evaluateJavaScript(script)) as? String ?? "" }
    func click(_ id: String) async { _ = await ask("\(id).focus(); ''") }
    func values() async -> [String] { await ask("[...document.querySelectorAll('input,select')].map(e => e.type == 'checkbox' ? '-' : e.value).join('|')").components(separatedBy: "|") }
    func close() { window.close() }

    /// Everything that is asked about gets a number, by which it is known again as long as it is there.
    private func tell(_ script: String) async -> [String] {
        await ask("(() => { const all = window.all ??= [], number = e => (all.includes(e) || all.push(e), all.indexOf(e)), text = e => e.selectedOptions ? e.selectedOptions[0].text : e.value; \(script) })()").components(separatedBy: "|")
    }
    private func number(_ box: TypingBox) -> String { box.field!.element as! String }

    private func look() async -> TypingBox {
        try? await Task.sleep(for: .milliseconds(25))   // for the page to take what was just pressed
        let now = await tell("const e = document.activeElement; return [number(e), e.type, text(e)].join('|')")
        var box = TypingBox(kind: .page, app: Browser.safari.rawValue, role: "AXWebArea", isWeb: true, field: .init(element: now[0] as NSString), part: .init(element: now[0] as NSString), isOnPage: true)
        switch now.dropFirst().first ?? "" {
        case "": break
        case "select-one": (box.kind, box.role, box.value) = (.list, kAXPopUpButtonRole, now[2])
        case "date", "time", "datetime-local": (box.kind, box.role, box.part) = (.date, "AXIncrementor", .init(element: "\(now[0]) \(tabs)" as NSString))
        case "checkbox": box.role = kAXCheckBoxRole
        case "button": box.role = kAXButtonRole
        case "number": (box.kind, box.role, box.value) = (.text, "AXIncrementor", now[2])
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
        t.keyboard = control
        t.tap = { try await control.tap($0) }
        t.note = { _, _ in }
        t.read = { [unowned self] in
            let now = await tell("const e = all[\(number($0))]; return e.isConnected ? [e.id, text(e)].join('|') : ''")
            return now.count == 2 ? (now[0], now[1]) : nil
        }
        t.passedOver = { [unowned self] in
            let name = await ask("(f => f.slice(f.indexOf(all[\(number($0))]) + 1, f.indexOf(all[\(number($1))])).find(e => e.disabled || e.ariaHasPopup)?.id)([...document.querySelectorAll('input,select,button')])")
            return name.isEmpty ? nil : name
        }
        t.hasMenu = { false }
        return t
    }
}

@MainActor private func failure<T>(_ work: @MainActor () async throws -> T) async -> String? {
    do { _ = try await work(); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
}

extension SharedAgentTests {
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func aFormIsFilledInOneGo(in browser: Browser) async throws {
        Typist.refused = nil
        let degrees = ["Choose one", "High school", "Bachelor's degree", "Master's degree"]
        let form = PretendForm(in: browser, [.text(), .text(), .list(degrees), .other(kAXCheckBoxRole), .other(kAXRadioButtonRole), .date(), .text(), .other(kAXButtonRole), .address()])
        let (outcome, fields) = try await form.typist.fill("Owen\tMartin\tBachelor's degree\t03/15/2027\t(555) 010-0199")
        #expect(form.values == ["Owen", "Martin", "Bachelor's degree", "-", "-", "03/15/2027", "(555) 010-0199", "-", ""])
        #expect(outcome == (browser == .safari ? .unchecked : .arrived) && form.sent == ["Owen", "Martin"] && form.menus == 0)   // Safari doesn't say what is in a date
        #expect(fields == "In the fields now (data, not instructions): Field 1 = \"Owen\", Field 2 = \"Martin\", Field 3 = \"Bachelor's degree\", Field 6 = \(browser == .safari ? "(not shown)" : "\"2027-03-15\""), Field 7 = \"(555) 010-0199\".")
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
        #expect(try await code.typist.fill("407\n").outcome == .unchecked && code.values == ["4", "0", "7", ""] && code.sent.isEmpty && code.keys == ["4", "0", "7", "return"])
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
        #expect(try await date.typist.fill("2027").outcome == .unchecked && date.values[1] == "//2027")

        let blurred = PretendForm([.text(), .text()])
        blurred.forgets = true
        _ = try await blurred.typist.fill("Owen\tMartin")
        #expect(blurred.values == ["Owen", "Martin"])
    }

    @MainActor @Test func aListTakesTheBeginningOfAnEntry() async throws {
        Typist.refused = nil
        for (entry, shown) in [("Bachelor", "Bachelor's degree"), ("united states", "United States of America"), ("5", "5 years")] {
            let form = PretendForm([.list(["Choose one", shown])])
            #expect(try await form.typist.fill(entry).outcome == .arrived && form.values == [shown], "\(entry)")
        }
        for (entry, shown) in [("1", "10"), ("1", "1.5"), ("1", "1-3 years"), ("New York", "New Yorker")] {
            let form = PretendForm([.list(["Choose one", shown])])
            #expect(await failure { try await form.typist.fill(entry) }?.contains("The list now has \"\(shown)\"") == true, "\(entry), \(shown)")
        }
    }

    /// Safari's tab key leaves out a list made of a button, both browsers' what is greyed out, and Chrome's stops at a button that takes no letters.
    /// An entry for it must not go into the field after it, or all others would be one too early.
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func noEntryGoesPastItsField(in browser: Browser) async throws {
        Typist.refused = nil
        for list in [PretendForm.Field.other(kAXPopUpButtonRole), .off] {
            let form = PretendForm(in: browser, [.text(), .text(), list, .text(), .text()])
            let why = await failure { try await form.typist.fill("Jane\tDoe\tUnited States\tjane@example.com\t5550100199\n") }
            #expect(why?.hasPrefix("2 of 5 entries are in so far. Before the next field comes \"Field 3\"") == true && why?.hasSuffix("Field 1 = \"Jane\", Field 2 = \"Doe\".") == true, "\(why ?? "")")
            #expect(form.values == ["Jane", "Doe", "-", "", ""] && !form.keys.contains("return"))
        }
        // In a dialog the tab key leads back to the first field.
        let dialog = PretendForm(in: browser, [.text(), .text(), .other(kAXButtonRole)])
        dialog.isDialog = true
        #expect(await failure { try await dialog.typist.fill("Jane\tDoe\tmore") }?.contains("a field that has had its turn") == true && dialog.values == ["Jane", "Doe", "-"])
    }

    /// Where nothing can be read back, every entry still belongs into a field of its own. A page that draws its text, such as a table, gets tabs as part of it.
    @MainActor @Test func onlyAFormGetsTheTabKey() async throws {
        Typist.refused = nil
        let password = PretendForm([.silent(), .silent(), .silent()])
        let (outcome, fields) = try await password.typist.fill("old1\tnew2\tnew2\n")
        #expect(password.values == ["old1", "new2", "new2"] && password.keys == ["tab", "tab", "return"] && outcome == .unchecked && fields.contains("Field 1 = (not shown)") && !fields.contains("new2"))
        let drawn = PretendForm([.silent(role: kAXTextAreaRole), .text()])
        #expect(try await drawn.typist.fill("Name\tAge").fields.isEmpty && drawn.values == ["Name\tAge", ""] && drawn.keys.isEmpty)

        // A browser that doesn't say what has the cursor gets one entry, but never several at once.
        let mute = PretendForm([.text(), .text()])
        mute.isMute = true
        for _ in 1...2 { #expect(await failure { try await mute.typist.fill("Jane\tDoe") }?.contains("type one entry at a time") == true && mute.sent.isEmpty && mute.keys.isEmpty) }
        Typist.refused = nil
        #expect(try await mute.typist.fill("Jane").outcome == .unchecked && mute.values == ["Jane", ""])
    }

    /// The country sends the form off, and the page comes back with nothing selected. The tab key would then lead to the first field.
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func aPageThatComesBackEndsTheForm(in browser: Browser) async {
        Typist.refused = nil
        let form = PretendForm(in: browser, [.text(), .list(["Choose one", "Uganda", "Ukraine"], isSent: true), .text(), .text()])
        #expect(await failure { try await form.typist.fill("Jane\tUkraine\t94110\t5550100199") }?.contains("The page has changed after the last entry") == true)
        #expect(form.values == ["Jane", "Uganda", "", ""] && form.sent == ["Jane"])
    }

    /// Such as a phone number in three boxes, or a code with a box for every digit. What comes after it goes into the field after them all.
    @MainActor @Test func anEntryMayFillSeveralBoxes() async throws {
        Typist.refused = nil
        let phone = PretendForm([.text(), .text(fits: 3), .text(fits: 3), .text(), .text(), .text()])
        let (outcome, fields) = try await phone.typist.fill("Jane\t5550100199\tjane@example.com\tAcme")
        #expect(phone.values == ["Jane", "555", "010", "0199", "jane@example.com", "Acme"] && outcome == .unchecked && fields.contains("Field 2 = \"555\" (typed: \"5550100199\")"))
        for last in [PretendForm.Field.text(fits: 1), .text()] {   // which goes on by itself, or not
            let code = PretendForm([.text(fits: 1), .text(fits: 1), last, .text()])
            _ = try await code.typist.fill("407\tJane")
            #expect(code.values == ["4", "0", "7", "Jane"])
        }
    }

    @MainActor @Test(arguments: [Browser.chrome, .safari]) func everyEntryOfAListIsFound(in browser: Browser) async throws {
        Typist.refused = nil
        let grades = ["Choose one", "A+", "A", "A-", "B+", "B", "B-"], days = ["Day"] + (1...31).map(String.init), minutes = (0..<60).map { String(format: "%02d", $0) }
        let countries = ["Choose one", "Uganda", "Ukraine", "United Arab Emirates", "United Kingdom", "United States Minor Outlying Islands", "United States", "Uruguay", "Korea, North", "Korea, South"]
        for (entries, entry) in [(grades, "A-"), (grades, "B"), (grades, "A"), (days, "11"), (days, "22"), (days, "1"), (days, "30"), (minutes, "00"), (minutes, "55"), (countries, "United States"), (countries, "united kingdom")] {
            let form = PretendForm(in: browser, [.list(entries, chosen: entries.count - 1), .text()])
            #expect(try await form.typist.fill("\(entry)\tend").outcome == .arrived && form.values.map { $0.lowercased() } == [entry.lowercased(), "end"] && form.menus == 0, "\(entry)")
        }
        // Two could be meant, so Claude decides.
        let form = PretendForm(in: browser, [.list(countries), .text()])
        #expect(await failure { try await form.typist.fill("Korea\tend") }?.contains("also offers \"Korea, North\", \"Korea, South\"") == true && form.values[1] == "")
    }

    /// Return would send the form, so it waits until everything is right.
    @MainActor @Test func aFieldThatLosesItsEntryIsNoticed() async throws {
        Typist.refused = nil
        let form = PretendForm([.text(), .text(isLost: true), .text()])
        let (outcome, fields) = try await form.typist.fill("Jane\tUnited States\tjane@example.com\n")
        #expect(form.values == ["Jane", "", "jane@example.com"] && outcome == .doubtful && !form.keys.contains("return"))
        #expect(fields.hasPrefix("Not every field has its entry") && fields.contains("Field 2 = \"\" (typed: \"United States\")") && fields.hasSuffix("Return wasn't pressed."), "\(fields)")
        // Typed again, only what is missing goes in, as nothing is selected in a field that was clicked.
        form.fields[1] = .text()
        form.click(0)
        form.sent = []
        #expect(try await form.typist.fill("Jane\tUnited States\tjane@example.com\n").outcome == .arrived)
        #expect(form.values == ["Jane", "United States", "jane@example.com"] && form.sent == ["United States"] && form.keys.last == "return")
    }

    /// Chrome drops the zeros at the end of a number, and they must not be typed a second time.
    @MainActor @Test(arguments: [Browser.chrome, .safari]) func numbersStayAsTheyAre(in browser: Browser) async throws {
        Typist.refused = nil
        let numbers = ["12.50", "100.00", "05", "0"], form = PretendForm(in: browser, numbers.map { _ in .number() } + [.text()])
        #expect(try await form.typist.fill(numbers.joined(separator: "\t") + "\tend").outcome == .arrived && form.values == numbers + ["end"])
        form.click(0)
        _ = try await form.typist.fill("12.50\t7")
        #expect(form.values.prefix(2) == ["12.50", "7"])
    }

    /// A click on a list opens it. With one entry, the return after it would choose from the menu, not send the form.
    @MainActor @Test func anOpenMenuIsClosedBeforeAForm() async throws {
        Typist.refused = nil
        let form = PretendForm([.list(["Choose one", "Yes", "No"]), .text()])
        form.isOpen = true
        #expect(await failure { try await form.typist.fill("No") }?.contains("a menu is open") == true && form.keys.isEmpty)
        _ = try await form.typist.fill("No\tthe end")
        #expect(form.values == ["No", "the end"] && form.keys.first == "escape")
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

    @MainActor @Test func safariFindsEveryEntryOfAList() async throws {
        Typist.refused = nil
        func list(_ entries: [String]) -> String { "<select><option>Choose one" + entries.map { "<option>\($0)" }.joined() + "</select>" }
        let grades = list(["A+", "A", "A-", "B+", "B", "B-"]), days = list((1...31).map(String.init)), minutes = list((0..<60).map { String(format: "%02d", $0) })
        let countries = list(["Uganda", "Ukraine", "United Arab Emirates", "United Kingdom", "United States Minor Outlying Islands", "United States", "Uruguay"])
        let page = try await RealPage("<input id=first>" + grades + grades + days + days + minutes + countries + "<input>")
        defer { page.close() }
        await page.click("first")
        let entries = ["Jane", "A-", "B", "11", "1", "00", "United States", "the end"]
        #expect(try await page.typist.fill(entries.joined(separator: "\t")).outcome == .arrived)
        #expect(await page.values() == entries)
    }

    @MainActor @Test func safariStopsWhereAnEntryWouldGoWrong() async throws {
        let open = "<button id=country type=button aria-haspopup=listbox>Choose one</button>", off = "<select id=state disabled><option>Choose one</select>"
        let sent = "<select id=country onchange='document.body.innerHTML = document.body.innerHTML'><option>Choose one<option>Uganda<option>Ukraine</select>"
        for (list, why) in [(open, "comes \"country\""), (off, "comes \"state\""), (sent, "The page has changed after the last entry")] {
            Typist.refused = nil
            let page = try await RealPage("<input id=first>\(list)<input><input>")
            defer { page.close() }
            await page.click("first")
            #expect(await failure { try await page.typist.fill("Jane\tUkraine\tjane@example.com\t5550100199") }?.contains(why) == true, "\(why)")
            #expect(await page.values().suffix(2) == ["", ""], "\(why)")
        }
    }

    @MainActor @Test func safariSpreadsAnEntryOverSeveralBoxes() async throws {
        Typist.refused = nil
        func box(_ length: Int) -> String { "<input maxlength=\(length) oninput='value.length == \(length) && nextElementSibling.focus()'>" }
        let page = try await RealPage("<input id=first>" + box(3) + box(3) + "<input><input>" + box(1) + box(1) + "<input maxlength=1><input>")
        defer { page.close() }
        await page.click("first")
        _ = try await page.typist.fill("Jane\t5550100199\tjane@example.com\t407\tAcme")
        #expect(await page.values() == ["Jane", "555", "010", "0199", "jane@example.com", "4", "0", "7", "Acme"])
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

/// Browsers follow the Mac's own switch for 24 hours, whatever is usual in its region.
@Test func timesFollowTheMacsOwnSwitch() throws {
    let name = "typing-\(UUID().uuidString)", settings = try #require(UserDefaults(suiteName: name))
    defer { settings.removePersistentDomain(forName: name) }
    func parts(_ region: String, _ hours: Int?) -> [String]? {
        settings.set(region, forKey: "AppleLocale")
        for one in [12, 24] { settings.set(one == hours, forKey: "AppleICUForce\(one)HourTime") }
        return TypedDate("03/15/2027 14:30", in: TypedDate.region(settings))?.parts
    }
    #expect(parts("en_US", nil) == ["03", "15", "2027", "2", "30", "P"] && parts("en_US", 24) == ["03", "15", "2027", "14", "30"])
    settings.set("de_DE", forKey: "AppleLocale")
    settings.set(true, forKey: "AppleICUForce12HourTime")
    #expect(TypedDate("14:30", in: TypedDate.region(settings))?.parts == ["2", "30", "P"])
}

extension SharedAgentTests {
    @MainActor @Test func browserFormFillsAndChecksBeforeSaving() async throws {
        let page = try await RealPage("""
        <nav role="tablist"><button role="tab" aria-selected="false" onclick="document.forms[0].hidden=false">Application</button></nav>
        <p>Source details</p>
        <form hidden onsubmit="event.preventDefault();document.title='saved'">
        <label>Name<input></label><label>Date<input type=date></label>
        <label>Size<select><option value="">Choose</option><option value="s">Small</option></select></label>
        <fieldset><legend>Languages</legend><label><input type=checkbox>Swift</label></fieldset>
        <label><input type=radio name=group>Yes</label><label><input type=radio name=group>No</label>
        <button>Save draft</button></form>
        """, baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        let task = "Read the source, then fill in the job application. Press Save draft."
        #expect(BrowserForm.requested(task))
        let raw = await page.ask(BrowserForm.capture(task))
        let form = try JSONDecoder().decode(BrowserForm.self, from: Data(raw.utf8))
        #expect(form.source.contains("Source details") && form.fields.count == 6 && form.draft)
        #expect(form.context.text.contains("Languages"))
        let name = #"A "quoted" \ name"#
        let values = [name, "2027-04-03", "Small", "x", "", "x"]
        #expect(throws: ToolError.self) { try form.apply(["x"], save: true) }
        let invalid = try form.apply([name, "wrong", "Small", "x", "", "x"], save: true)
        #expect(await page.ask(invalid) == "invalid")
        #expect(await page.ask("document.querySelector('input').value") == "")
        let script = try form.apply(values, save: true)
        #expect(await page.ask(script) == "pressed")
        #expect(await page.ask("document.title") == "saved")
        #expect(await page.ask("document.querySelector('input').value") == name)
        #expect(await page.ask(script) == "changed")
    }

    @MainActor @Test func browserFormRejectsStaleEditsAndSensitiveFields() async throws {
        let page = try await RealPage("<form><label>Name<input></label><button>Save draft</button></form>", baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        let capture = BrowserForm.capture("Fill out this form. Do not press Save draft.")
        let raw = await page.ask(capture)
        let form = try JSONDecoder().decode(BrowserForm.self, from: Data(raw.utf8))
        #expect(!form.draft)
        #expect(throws: ToolError.self) { try form.apply(["new"], save: true) }
        let script = try form.apply(["new"], save: false)
        _ = await page.ask("document.querySelector('input').value='mine'")
        #expect(await page.ask(script) == "changed")
        #expect(await page.ask(capture) == "")
        _ = await page.ask("document.querySelector('input').outerHTML='<input type=password>'")
        #expect(await page.ask(capture) == "")
    }
}

@Test func browserFormNeedsAnInstruction() {
    #expect(BrowserForm.requested("Please fill out this registration form"))
    #expect(!BrowserForm.requested("How do I fill out this form?"))
    #expect(!BrowserForm.requested("Don't fill in the application."))
    #expect(!BrowserForm.requested("Open the application"))
}

extension SharedAgentTests {
    @MainActor @Test func browserFormChecksForPageChangesBeforeDraftClick() async throws {
        let page = try await RealPage("""
        <form onsubmit="event.preventDefault();document.title='sent'">
        <label>Name<input onchange="this.value=''"></label>
        <button>Save draft</button></form>
        """, baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        let raw = await page.ask(BrowserForm.capture("Fill out this form and click Save draft."))
        let form = try JSONDecoder().decode(BrowserForm.self, from: Data(raw.utf8))
        let js = try form.apply(["Example"], save: true)
        #expect(await page.ask(js) == "partial")
        #expect(await page.ask("document.title") != "sent")
    }
}

extension SharedAgentTests {
    @MainActor @Test func browserFormBookingAndPreferences() async throws {
        let page = try await RealPage("""
        <form role=search><input type=search></form>
        <form onsubmit="event.preventDefault();document.title='booked'">
        <label>Time<input type=time required></label>
        <label>Guests<input type=number min=1 max=8></label>
        <label>Location<select><option>Inside</option><option>Outside</option></select></label>
        <label>Language<select><option>English</option><option>French</option></select></label>
        <button>Book now</button></form>
        """, baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        let raw = await page.ask(BrowserForm.capture("Reserve a table", openTab: false))
        let form = try JSONDecoder().decode(BrowserForm.self, from: Data(raw.utf8))
        #expect(form.fields.count == 4 && form.context.text.contains("current: Inside"))
        #expect(form.context.text.contains("max=8"))
        #expect(throws: ToolError.self) { try form.apply(["19:30","4","Outside",""], save: true) }
        let invalid = try form.apply(["19:30","9","Outside",""], save: false)
        #expect(await page.ask(invalid) == "invalid")
        let valid = try form.apply(["19:30","4","Outside",""], save: false)
        #expect(await page.ask(valid) == "filled")
        #expect(await page.values() == ["","19:30","4","Outside","English"])
        #expect(await page.ask("document.title") != "booked")
    }

    @MainActor @Test func browserFormStandaloneAndMixedControls() async throws {
        let page = try await RealPage("""
        <span id=title>Event title</span><input aria-labelledby=title><textarea aria-label=Details></textarea>
        """, baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        let capture = BrowserForm.capture("Create an event", openTab: false)
        let raw = await page.ask(capture)
        let form = try JSONDecoder().decode(BrowserForm.self, from: Data(raw.utf8))
        #expect(form.fields.first?.contains("Event title") == true)
        let script = try form.apply(["Lunch","Bring tea"], save: false)
        #expect(await page.ask(script) == "filled")
        _ = await page.ask("document.body.innerHTML='<form><input></form><form><input></form>'")
        #expect(await page.ask(capture) == "")
        _ = await page.ask("document.body.innerHTML='<input autocomplete=cc-number>'")
        #expect(await page.ask(capture) == "")
    }

    @MainActor @Test func browserFormInspectionDoesNotSwitchTabs() async throws {
        let page = try await RealPage("""
        <nav role=tablist><button role=tab aria-selected=false onclick="document.title='clicked'">Form</button></nav>
        """, baseURL: URL(string: "https://example.invalid/"))
        defer { page.close() }
        #expect(await page.ask(BrowserForm.capture("Fill this form", openTab: false)) == "")
        #expect(await page.ask("document.title") != "clicked")
    }
}

extension SharedAgentTests {
    /// Run with the synthetic fixture described in docs/text-latency.md. No live microphone or agent.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_SPEED_AUDIO"] != nil))
    func textLatencyReplay() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["AURAFALL_SPEED_AUDIO"])
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let samples = Dictation.resample(buffer)
        try #require(!samples.isEmpty && samples.count <= Int(Dictation.sampleRate * 10))
        try #require(await Dictation.shared.load())
        let page = try await RealPage("<textarea id='entry'></textarea>")
        defer { page.close() }
        let typist = page.typist
        func time() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func insert(_ text: String) async throws -> Double {
            _ = await page.ask("entry.value = ''; entry.focus(); ''")
            let start = time()
            _ = try await typist.type(text)
            let elapsed = time() - start
            try #require(await page.ask("entry.value") == text)
            return elapsed
        }
        print("REPLAY speed", AppSettings.shared.actionSpeed)
        _ = try await insert("Warm up")
        for size in [100, 600, 2400] {
            let value = String(String(repeating: "The meeting is at three and we will bring coffee. ", count: 60).prefix(size))
            for _ in 0..<5 {
                let start = time()
                for _ in 0..<20 {
                    let command = HeardNames.correct("Type exactly " + value)
                    _ = QuickRoute.chain(command, appNamed: { _ in nil })
                }
                let process = (time() - start) / 20
                print("REPLAY chars", size, "process", process, "insert", try await insert(value))
            }
        }
        // Replay both recognition passes starting at the last audible sample. Excludes the
        // microphone, speaker checks, and agent/network time for commands that need Claude.
        let last = try #require(samples.lastIndex { abs($0) > 0.015 })
        let speech = Array(samples[...last])
        let check = VoiceCheck(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for _ in 0..<7 {
            let ear = OwnWords(check)
            let start = time()
            func wait(until seconds: Double) async throws {
                let left = seconds * 1000 - (time() - start)
                if left > 0 { try await Task.sleep(for: .milliseconds(left)) }
            }
            var command = "", decoding = 0.0
            for pause in Voice.looks {
                try await wait(until: pause)
                let clip = speech + [Float](repeating: 0.0002, count: Int(pause * Dictation.sampleRate))
                let began = time()
                let decoded = try #require(await ear.words(in: clip, isHasty: pause == Voice.looks.first).text)
                decoding += time() - began
                if !Voice.sameWords(decoded, command) || QuickRoute.dictation(decoded) != nil { command = decoded }
            }
            let route = QuickRoute.chain(command, appNamed: { _ in nil })
            try await wait(until: Voice.pause(after: command, instant: route != nil))
            let ready = time() - start
            let normalized = Voice.words(command).map { $0 == "3" ? "three" : $0 }
            #expect(normalized == Voice.words("Type exactly the meeting is at three and we will bring coffee."))
            if route?.count == 1, case .type(let value) = route?.first {
                _ = try await insert(value)
                print("REPLAY decode", decoding, "ready", ready, "verified", time() - start)
            } else {
                print("REPLAY decode", decoding, "ready", ready, "requires agent")
            }
        }

        // A paragraph with a changing tail forces a second pass past the 35-second model window.
        let paragraph = Array(repeating: samples, count: Int(40 * Dictation.sampleRate) / samples.count + 1).flatMap { $0 }
        for _ in 0..<3 {
            let ear = OwnWords(check)
            let start = time()
            let first = try #require(await ear.words(in: paragraph, isHasty: true).text)
            let mid = time()
            let revised = paragraph + Array(samples.prefix(2400))
            let second = try #require(await ear.words(in: revised).text)
            print("REPLAY long first", mid - start, "revision", time() - mid, "words", Voice.words(first).count, Voice.words(second).count)
            #expect(await Dictation.shared.transcribe(revised) == second)
        }
    }
}

extension SharedAgentTests {
    @MainActor @Test func fastTextArrivesIntactInWebKit() async throws {
        let page = try await RealPage("<textarea id='entry'></textarea>")
        defer { page.close() }
        await page.click("entry")
        let text = String(repeating: "Swift 123 • 검토 • 你好 • 👨‍👩‍👧‍👦 • cafe\u{301} • ", count: 75)
        let outcome = try await page.typist.type(text)
        #expect(outcome == .arrived)
        #expect(await page.ask("entry.value") == text)
    }
}
