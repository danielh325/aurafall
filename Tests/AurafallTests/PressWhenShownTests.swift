import AppKit
import Testing
@testable import Aurafall

private typealias Thing = PressWhenShown.Thing

/// A window that changes by itself and when something in it is pressed.
@MainActor private final class PretendWindow {
    let opened = Date()
    var time: TimeInterval { Date().timeIntervalSince(opened) }
    var pressed: [(thing: Thing, at: TimeInterval)] = []
    var list: (PretendWindow) -> [Thing]?, words: (PretendWindow) -> [Thing] = { _ in [] }, seen = PressWhenShown.Sight()
    init(_ list: @escaping (PretendWindow) -> [Thing]?) { self.list = list; PressWhenShown.last = nil }

    func press(_ name: String, seconds: Double? = nil) async throws {
        _ = try await PressWhenShown.run(name, seconds: seconds, in: .init(list: { self.list(self) }, words: { self.words(self) }, seen: { self.seen },
                                                                            press: { self.pressed.append(($0, self.time)) }))
    }
    /// What Claude is told when it doesn't work.
    func refusal(_ name: String, seconds: Double? = nil) async -> String {
        do { try await press(name, seconds: seconds); return "pressed" } catch { return (error as? ToolError)?.message ?? "\(error)" }
    }
}

private func button(_ name: String, _ id: Int, x: CGFloat = 100, y: CGFloat = 300, role: String = "AXButton", enabled: Bool = true, layer: String? = nil) -> Thing {
    Thing(info: UIElementInfo(role: role, name: name, value: "", frame: CGRect(x: x, y: y, width: 80, height: 24), enabled: enabled, layer: layer), id: id)
}
private func words(_ text: String, _ id: Int, y: CGFloat = 40, isRead: Bool = false) -> Thing {
    Thing(info: UIElementInfo(role: "AXStaticText", name: "", value: text, frame: CGRect(x: 110, y: y, width: 60, height: 16), enabled: true), id: id, isRead: isRead)
}

@MainActor struct PressWhenShownTests {
    @Test func comparesNamesTheWayPeopleReadThem() {
        for (said, shown) in [("Download", "download"), ("Save As", "Save As…"), ("save as...", "Save As…"), ("Don't Save", "Don’t Save"), ("Next", "Next →"), ("New  Folder", " New Folder"), ("+", "+")] {
            #expect(PressWhenShown.plain(said) == PressWhenShown.plain(shown), "\(said)")
        }
        for (said, shown) in [("Save", "Save As…"), ("Save", "Don't Save"), ("Next", "Next page"), ("C", "C++"), ("+", "-")] {
            #expect(PressWhenShown.plain(said) != PressWhenShown.plain(shown), "\(said)")
        }
        // What the light reader makes of them on an ordinary monitor.
        for (read, name) in [("Sav8", "Save"), ("N8Xt", "Next"), ("In8tall", "Install"), ("Choo80 fi10", "Choose file"), ("Flnl8h", "Finish"), ("C1088", "Close"), ("Setting8", "Settings"), ("Pa90 8", "Page 8")] {
            #expect(PressWhenShown.isAlike(PressWhenShown.plain(read), PressWhenShown.plain(name)), "\(read)")
        }
        for (read, name) in [("Stop", "Step"), ("New", "Now"), ("Clone", "Close"), ("Export", "Import"), ("Page 8", "Page 9"), ("Page 1", "Page 10"), ("Saved", "Save")] {
            #expect(!PressWhenShown.isAlike(PressWhenShown.plain(read), PressWhenShown.plain(name)), "\(read)")
        }
    }

    @Test func staysInTheAppThatIsMeant() async throws {
        defer { PressWhenShown.app = nil }
        for look in [{ _ = try await $0.list() }, { _ = try await $0.words() }, { try await $0.press(button("Continue", 1)) }] as [(PressWhenShown.Window) async throws -> Void] {
            PressWhenShown.app = 1   // and this test has come to the front by itself
            let error = await #expect(throws: ToolError.self) { try await look(.front(of: { .current })) }
            #expect(error?.message.contains("Another app") == true)
        }
        PressWhenShown.finished("click")
        #expect(PressWhenShown.app == 1)
        PressWhenShown.finished("open_url")   // which is there to bring up another one
        #expect(PressWhenShown.app != 1)
    }

    @Test func findsWhatIsMeant() {
        func ids(_ names: [String], _ things: [Thing]) -> [AnyHashable] { PressWhenShown.match(names, in: things).map(\.id) }
        #expect(ids(["save"], [words("Save", 1), button("Save", 2), button("Save As…", 3)]) == [2])                          // a control before mere words
        #expect(ids(["save"], [button("Save", 1), button("Save", 2, y: 400, layer: "menu")]) == [2])                         // what is open on top
        #expect(ids(["save"], [button("Save", 1), button("Replace", 2, layer: "sheet")]) == [])                              // not behind a sheet
        #expect(ids(["save"], [button("Save", 1, enabled: false), button("Save", 2, y: 400)]) == [2])
        #expect(ids(["save"], [button("Save", 1), button("Save", 2, y: 400)]) == [1, 2])                                     // which one? Claude looks
        #expect(ids(["download"], [button("Download", 1, role: "AXLink"), button("Download", 2)]) == [2])                    // one inside the other
        #expect(ids(["export", "save"], [button("Save", 1), button("Export…", 2)]) == [2])                                   // the first name counts first
        #expect(ids(["close"], [button("x — Close", 1)]) == [1])
        #expect(ids(["report"], [button("", 1, role: "AXRow"), words("Report", 2)]) == [2])
    }

    @Test func tellsButtonsApartInAPicture() throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 200)), names = ["Don't Save", "Cancel", "Save", "Save As…", "Download"]
        view.appearance = NSAppearance(named: .aqua)
        var x: CGFloat = 20
        let buttons = names.map { name in
            let b = NSButton(title: name, target: nil, action: nil)
            b.bezelStyle = .rounded
            b.sizeToFit()
            b.setFrameOrigin(NSPoint(x: x, y: 60))
            x = b.frame.maxX + 8
            view.addSubview(b)
            return b
        }
        for (sharpness, enlarged) in [(2.0, 1.0), (1.0, 3.0)] {   // a Retina screen and an ordinary one
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(600 * sharpness), pixelsHigh: Int(200 * sharpness), bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = view.bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill()
            view.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: rep)
            let read = ScreenText.read(try #require(rep.cgImage), enlarged: enlarged)
            for (name, b) in zip(names, buttons) {
                let found = read.filter { PressWhenShown.plain($0.text) == PressWhenShown.plain(name) }
                #expect(found.count == 1, "\(name) at \(sharpness): \(read.map(\.text))")
                guard let place = found.first?.frame else { continue }
                #expect(b.frame.contains(NSPoint(x: place.midX * 600, y: 200 - place.midY * 200)), "\(name)")
            }
        }
    }
}

extension SharedAgentTests {
    @MainActor @Test func pressesTheMomentItShowsUp() async throws {
        let late = PretendWindow { [words("Release 2.1", 1)] + ($0.time > 0.6 ? [button("Download", 2)] : []) }
        try await late.press("Download")
        let took = late.pressed[0].at - 0.6
        print("pressed \(Int(took * 1000)) ms after it showed up")
        #expect(late.pressed.count == 1 && took < 1)

        let grey = PretendWindow { [button("Download", 2, enabled: $0.time > 0.4)] }
        try await grey.press("Download")
        #expect(grey.pressed[0].at > 0.4)

        // Slides into place: pressed once it stands still.
        let sliding = PretendWindow { [button("Save", 2, y: max(300, 400 - $0.time * 200), layer: "sheet")] }
        try await sliding.press("Save")
        #expect(sliding.pressed[0].thing.info.frame?.minY == 300)

        // A heading with the same words comes first.
        let page = PretendWindow { [words("Download", 1)] + ($0.time > 0.2 ? [button("Download", 2)] : []) }
        try await page.press("Download")
        #expect(page.pressed.map(\.thing.id) == [2])
    }

    @MainActor @Test func readsThePictureOfWindowsWithoutAList() async throws {
        let canvas = PretendWindow { _ in [] }
        canvas.words = { $0.time > 0.3 ? [words("D0wnload", 1, isRead: true)] : [] }
        try await canvas.press("Download")
        #expect(canvas.pressed.count == 1 && canvas.pressed[0].thing.isRead)

        // It was there by the first look, but not yet when Claude looked.
        let quick = PretendWindow { _ in [] }
        quick.words = { _ in [words("Release 2", 1, isRead: true), words("Download", 1, y: 80, isRead: true)] }
        quick.seen = .init(list: [], words: [words("Release 1", 1, isRead: true)])
        PressWhenShown.did("click")
        try await quick.press("Download")
        #expect(quick.pressed[0].at < 0.5)

        let toolbar = PretendWindow { _ in (0..<20).map { button("Tool \($0)", $0, x: CGFloat($0) * 90) } }
        var pictures = 0
        toolbar.words = { pictures += 1; return $0.time > 1.2 ? [words("Download", 1, isRead: true)] : [] }
        try await toolbar.press("Download")
        #expect(toolbar.pressed.count == 1 && pictures < 6)   // only now and then
    }

    @MainActor @Test func givesUpSoonAndSaysWhy() async {
        let missing = PretendWindow { _ in [button("Save", 1)] }, twins = PretendWindow { _ in [button("Save", 1), button("Save", 2, y: 400)] }, off = PretendWindow { _ in [button("Save", 1, enabled: false)] }
        async let first = missing.refusal("Download"), second = twins.refusal("Save"), third = off.refusal("Save")
        #expect(await first.contains("hasn't come up"))
        #expect(await second.contains("there 2 times"))
        #expect(await third.contains("greyed out") && missing.time < 4)

        // Something else came up, so a long time to wait doesn't help.
        let other = PretendWindow { $0.time < 0.4 ? [] : [button("Export", 1)] }
        #expect(await other.refusal("Save", seconds: 60).contains("hasn't come up") && other.time < 3.5)
        // But this one is still at it.
        let slow = PretendWindow { $0.time < 2.7 ? [words("Exporting video…", 1)] : [button("Open", 2)] }, grey = PretendWindow { [button("Continue", 1, enabled: $0.time > 2.7)] }
        async let open: Void? = try? slow.press("Open", seconds: 11), go: Void? = try? grey.press("Continue", seconds: 11)
        _ = await (open, go)
        #expect(slow.pressed.count == 1 && grey.pressed.count == 1)
        #expect(PressWhenShown.isWorking([words("Please wait", 1)]) && !PressWhenShown.isWorking([words("Settings", 1), words("Nothing is missing.", 2), button("New Meeting…", 3)]))
    }

    /// Three pages, each with the same button in the same place.
    @MainActor @Test func sameButtonOnTheNextPage() async throws {
        let topics = ["", "Language", "Theme", "Folder", "Sounds"]
        for answerTime in [0.0, 0.7] {
            func page(_ w: PretendWindow) -> Int { 1 + w.pressed.filter { $0.at + answerTime < w.time }.count }
            let form = PretendWindow { w in [button("Next", 7), words("Step \(page(w)) of 4", 1), words(topics[page(w)], 2), words("Choose your \(topics[page(w)])", 3)] }
            var pages: [Int] = []
            for _ in 1...3 { try await form.press("Next"); pages.append(1 + form.pressed.dropLast().filter { $0.at + answerTime < form.pressed.last!.at }.count) }
            #expect(pages == [1, 2, 3], "\(answerTime)")
        }
        // Clocks, a status line and a button that is made anew each time aren't a new page.
        let stuck = PretendWindow { w in [button("Next", Int(w.time * 20)), words("Step 1 of 4", 1), words("Time left: \(Int(w.time * 3))", 2), words("\(Int(w.time * 7)) online", 3), words(w.pressed.isEmpty ? "Ready" : "Saved", 4)] }
        try await stuck.press("Next")
        #expect(await stuck.refusal("Next", seconds: 2).contains("the one from before") && stuck.pressed.count == 1)
        // The same after an ordinary click there.
        PressWhenShown.last = .init(point: CGPoint(x: 140, y: 312))
        #expect(await stuck.refusal("Next", seconds: 2).contains("the one from before") && stuck.pressed.count == 1)

        // Nor does a look between two steps change anything, as Claude sees it only after the last one.
        PressWhenShown.did("click")
        Tools.$batching.withValue(true) { PressWhenShown.looked() }
        #expect(PressWhenShown.last != nil)
        PressWhenShown.looked()
        #expect(PressWhenShown.last == nil)

        // In a picture the same button can read differently once the pointer is over it.
        let canvas = PretendWindow { _ in [] }
        canvas.words = { w in [words(w.pressed.isEmpty ? "Next" : "N8xt", 1, y: 300, isRead: true), words("Step 1 of 4", 1, isRead: true), words("Language", 1, y: 80, isRead: true)] }
        try await canvas.press("Next")
        #expect(await canvas.refusal("Next", seconds: 2).contains("the one from before") && canvas.pressed.count == 1)
        // While the next page loads, the button is all that is left of this one.
        let loading = PretendWindow { w in
            let time = w.pressed.first.map { w.time - $0.at } ?? 0, page = time < 0.2 ? 1 : 2
            return [button("Next", 7)] + (0.2..<1.2 ~= time ? [words("Loading…", 9)] : [words("Step \(page) of 4", 1), words(topics[page], 2), words("Choose your \(topics[page])", 3)])
        }
        try await loading.press("Next")
        try await loading.press("Next")
        #expect(loading.pressed[1].at - loading.pressed[0].at > 1.2)

        // The same with something typed on each page. The next one may be slow, and what is typed before it comes changes nothing.
        for answerTime in [0.0, 1.3] {
            let form = PretendWindow { w in
                let page = w.pressed.isEmpty || w.time < w.pressed[0].at + answerTime ? 1 : 2
                return [button("Next", 7), words("Step \(page) of 4", 1), words(topics[page], 2), words("Choose your \(topics[page])", 3)]
            }
            try await form.press("Next")
            PressWhenShown.did("type_text", ["text": "Ada"])
            PressWhenShown.did("press_keys", ["keys": "tab"])
            try await form.press("Next")
            #expect(form.pressed[1].at - form.pressed[0].at > answerTime, "\(answerTime)")
        }

        // Claude clicks the first one itself; the second page is there at once, or slow.
        for answerTime in [0.0, 1.2] {
            func things(_ page: Int) -> [Thing] { [button("Next", 7), words("Step \(page) of 4", 1), words(topics[page], 2), words("Choose your \(topics[page])", 3)] }
            let form = PretendWindow { things($0.time < answerTime ? 1 : 2) }
            form.seen = .init(list: things(1), words: [])
            PressWhenShown.did("click")
            PressWhenShown.last?.point = CGPoint(x: 140, y: 312)
            try await form.press("Next")
            #expect(form.pressed.count == 1 && form.pressed[0].at > answerTime && form.pressed[0].at < answerTime + 1, "\(answerTime): \(form.pressed.map(\.at))")
        }
    }

    /// The page Claude saw, then another one with the same button.
    @MainActor @Test func waitsForTheNewPage() async throws {
        let old = [button("Download", 1), words("Release 1", 2), words("From May", 3), words("Fixes the clock", 4)], new = [button("Download", 11), words("Release 2", 12), words("From June", 13), words("New colours", 14)]
        for answerTime in [1.3] {   // longer than anything there before has to stay the same
            let page = PretendWindow { $0.time < answerTime ? old : new }
            page.seen = .init(list: old, words: [])
            PressWhenShown.did("click")   // the link to release 2
            try await page.press("Download")
            #expect(page.pressed.map(\.thing.id) == [11], "\(answerTime)")

            // The same in a window that can only be seen.
            func picture(_ lines: [String]) -> [Thing] { lines.enumerated().map { words($1, 0, y: CGFloat($0) * 40, isRead: true) } }
            let canvas = PretendWindow { _ in [] }, before = picture(["Download", "Release 1", "From May", "Fixes the clock"])
            for seen in [PressWhenShown.Sight(list: [], words: before), .init(list: old)] {   // Claude's look may have found a list, and this one not
                let start = canvas.time
                canvas.words = { $0.time - start < answerTime ? before : picture(["Download", "Release 2", "From June", "New colours"]) }
                (canvas.seen, PressWhenShown.last) = (seen, nil)
                PressWhenShown.did("click")
                try await canvas.press("Download")
                #expect(canvas.pressed.last!.at - start > answerTime, "\(answerTime)")
            }

            // Two pages that Claude hasn't seen, with a link from one to the other.
            let site = PretendWindow { w in w.pressed.first.map { w.time < $0.at + answerTime } ?? true ? old + [button("Release 2", 4, y: 500, role: "AXLink")] : new }
            site.seen = .init(list: [words("Releases", 21)], words: [])
            PressWhenShown.did("click")
            try await site.press("Release 2")
            try await site.press("Download")
            #expect(site.pressed.map(\.thing.id) == [4, 11], "\(answerTime)")
        }
        // A search that is sent brings up another page, however long that takes.
        for typed in [["June\n"], ["June", "return"]] {
            let search = PretendWindow { $0.time < 1.5 ? old + [button("Month", 5, y: 500, role: "AXTextField")] : new }
            (search.seen, PressWhenShown.last) = (.init(list: [words("Releases", 21)], words: []), nil)
            PressWhenShown.did("click")
            try await search.press("Month")
            PressWhenShown.did("type_text", ["text": typed[0]])
            if typed.count > 1 { PressWhenShown.did("press_keys", ["keys": typed[1]]) }
            try await search.press("Download")
            #expect(search.pressed.map(\.thing.id) == [5, 11], "\(typed)")
        }
        // One that isn't sent makes the list shorter. Claude looks which one is left.
        let filter = PretendWindow { w in [button("Filter", 5, y: 500, role: "AXTextField")] + old }
        try await filter.press("Filter")
        PressWhenShown.did("type_text", ["text": "June"])
        #expect(await filter.refusal("Download").contains("the one from before") && filter.pressed.count == 1)
        // The browser comes to the front with the page that was open in it before.
        let browser = PretendWindow { $0.time < 0.3 ? [button("Open", 21)] : $0.time < 0.55 ? old : $0.time < 0.9 ? [] : new }
        (browser.seen, PressWhenShown.last) = (.init(list: [button("Open", 21)], words: []), nil)
        PressWhenShown.did("open_url")
        try await browser.press("Download")
        #expect(browser.pressed.map(\.thing.id) == [11])
        // It doesn't come, and Claude would have pressed the one it saw itself.
        let same = PretendWindow { _ in old }
        (same.seen, PressWhenShown.last) = (.init(list: old, words: []), nil)
        PressWhenShown.did("click")
        #expect(await same.refusal("Download").contains("the one from before") && same.pressed.isEmpty)
        // Unless it only now can be pressed.
        (same.seen, PressWhenShown.last) = (.init(list: [button("Download", 1, enabled: false)], words: []), nil)
        PressWhenShown.did("click")
        let start = same.time
        try await same.press("Download")
        #expect(same.pressed[0].at - start < 0.5)
    }

    /// Without a new page, what was there all along is what was meant.
    @MainActor @Test func goesOnInTheSameDialog() async throws {
        let dialog = PretendWindow { _ in [button("PNG", 1, role: "AXRadioButton"), button("Name", 3, y: 200, role: "AXTextField"), button("Export", 2, x: 400), button("Save", 4, x: 600)] }
        dialog.seen = .init(list: [button("Export…", 20)], words: [])
        PressWhenShown.did("click")
        try await dialog.press("PNG")
        try await dialog.press("Name")
        PressWhenShown.did("type_text", ["text": "Chart"])
        try await dialog.press("Export")
        #expect(dialog.pressed.map(\.thing.id) == [1, 3, 2] && dialog.time < 3)   // nothing here leads to another page
        // But Export may, so Claude looks before it goes on with what was there before.
        let start = dialog.time
        #expect(await dialog.refusal("Save").contains("the one from before") && dialog.pressed.count == 3 && dialog.time - start < 1.5)
        let formats = PretendWindow { w in [button("Format", 1, role: "AXPopUpButton"), button("Save", 2, x: 400)] + (w.pressed.count == 1 ? [button("PDF", 3, role: "AXMenuItem", layer: "menu")] : []) }
        for name in ["Format", "PDF", "Save"] { try await formats.press(name) }
        #expect(formats.pressed.map(\.thing.id) == [1, 3, 2])

        // What belongs to a choice can take a moment to follow it.
        let shop = PretendWindow { w in [button("Large", 1, role: "AXRadioButton"), button("Add", w.pressed.first.map { w.time > $0.at + 0.6 } == true ? 12 : 2, x: 400)] }
        for name in ["Large", "Add"] { try await shop.press(name) }
        #expect(shop.pressed.map(\.thing.id) == [1, 12])
        // And a tab has a page of its own.
        let tabs = PretendWindow { w in [button("Beta", 4, x: 400, role: "AXTab"), button("Open", 1)] }
        try await tabs.press("Beta")
        #expect(await tabs.refusal("Open").contains("the one from before") && tabs.pressed.count == 1)

        // Nothing done since Claude looked, so there is nothing to wait for.
        let still = PretendWindow { _ in [button("Download", 1)] }
        still.seen = .init(list: [button("Download", 1)], words: [])
        try await still.press("Download")
        #expect(still.pressed[0].at < 0.9)

        // A clock that goes on doesn't hold it up.
        let player = PretendWindow { [button("Loop", 1, role: "AXCheckBox"), button("Export", 2, x: 400), words("0:\(Int($0.time * 8))", 3)] }
        try await player.press("Loop")
        try await player.press("Export")
        #expect(player.pressed.count == 2 && player.time < 2.5)
    }

    /// Too much on the page to go through all of it in time, so only what can be seen counts.
    @MainActor @Test func hugePages() async throws {
        let huge = PretendWindow { _ in nil }
        huge.words = { _ in [words("Search", 1, isRead: true), words("Download", 1, y: 80, isRead: true)] }
        huge.seen = .init(words: [words("Search", 1, isRead: true)])
        PressWhenShown.did("click")
        try await huge.press("Download")
        #expect(huge.pressed.count == 1 && huge.time < 0.5)
        huge.words = { _ in [words("Download", 1, isRead: true), words("Download", 1, y: 80, isRead: true)] }
        #expect(await huge.refusal("Download").contains("there 2 times"))
        huge.words = { _ in [words("Delete everything?", 1, isRead: true), words("OK", 1, y: 80, isRead: true)] }
        #expect(await huge.refusal("OK").contains("confirm_action"))

        // Claude saw the button in the picture. It is on the list this time, and still the old one.
        let quicker = PretendWindow { _ in [button("Download", 1), words("Release 1", 2)] }
        quicker.seen = .init(words: [words("D0wnload", 1, isRead: true), words("Release 1", 1, y: 80, isRead: true)])
        PressWhenShown.did("click")
        #expect(await quicker.refusal("Download", seconds: 1.5).contains("the one from before") && quicker.pressed.isEmpty)

        // A list that takes long isn't asked for all the time.
        var looks = 0
        let slow = PretendWindow { _ in looks += 1; usleep(80_000); return (0..<20).map { button("Tool \($0)", $0, x: CGFloat($0) * 90) } }
        _ = await slow.refusal("Download", seconds: 1.6)
        #expect(looks < 7)
    }

    @MainActor @Test func asksBeforeAnythingRisky() async throws {
        for name in ["Send", "Buy now", "Place order", "Delete", "Don't Save", "Move to Trash", "Allow", "Post", "Pay $12", "Install", "Sign up", "Unsubscribe", "Move to Bin", "Empty Bin", "Disable", "Deactivate account", "Cancel subscription", "Revert", "Restore", "Sell", "Place Bid", "Go Live", "Start free trial", "Start my 7 day trial", "Confirm booking", "Close account", "Close my account", "发送", "注销", "삭제", "탈퇴"] { #expect(PressWhenShown.isRisky(PressWhenShown.plain(name)), "\(name)") }
        for name in ["Download", "Save", "Next", "Continue", "Open", "Cancel", "New Folder", "Sign in", "Signature", "Export…", "Settings", "Sender", "Posts", "Binary", "Leaves", "Callouts", "Seller", "Better", "Trademarks", "Start", "Confirm", "Close", "Close tab", "Live"] { #expect(!PressWhenShown.isRisky(PressWhenShown.plain(name)), "\(name)") }
        let mail = PretendWindow { _ in [button("Send", 1)] }
        #expect(await mail.refusal("Send").contains("confirm_action") && mail.pressed.isEmpty)
        try await Tools.$isApproved.withValue(true) { try await mail.press("Send") }
        #expect(mail.pressed.count == 1)

        // What "OK" does depends on what it answers.
        for (question, isPressed) in [("Delete 3 files?", false), ("This can't be undone.", false), ("That will be $20.", false), ("Move 3 files to the Bin?", false), ("Are you sure?", false), ("Your changes will be lost.", false), ("Format this disk?", false), ("Format “BACKUP”?", false), ("Do you want to format this SD card?", false), ("Format: PNG", true), ("Which format do you want?", true),
                                      ("Quit and close all windows?", false), ("Sign out of this Mac?", false), ("정말 나가시겠습니까?", false), ("Your file is ready.", true), ("Postal code", true), ("Closest shop", true)] {
            let dialog = PretendWindow { _ in [words(question, 1, y: 250), button("OK", 2)] }
            #expect(await dialog.refusal("OK").contains("confirm_action") != isPressed, "\(question)")
            #expect(dialog.pressed.isEmpty != isPressed, "\(question)")
        }
        let disk = PretendWindow { _ in [words("Format this disk?", 1, y: 250), button("Format", 2)] }
        #expect(await disk.refusal("Format").contains("confirm_action"))
        let hidden = PretendWindow { _ in [button("OK — Confirm deletion", 1)] }
        #expect(await hidden.refusal("OK").contains("confirm_action"))
        for question in ["De18te 3 fi1es?", "Dl8card changes?", "Purcha80 this item?"] {   // read from a picture, and not well
            let picture = PretendWindow { _ in [] }
            picture.words = { _ in [words(question, 1, isRead: true), words("OK", 1, y: 80, isRead: true)] }
            #expect(await picture.refusal("OK").contains("confirm_action") && picture.pressed.isEmpty, "\(question)")
        }
    }

    /// The whole way through the tools, with a user who says yes or no.
    @MainActor @Test func onlyApprovedStepsMayBeRisky() async {
        for says in ["approved", "Not approved."] {
            let mail = PretendWindow { $0.time > 0.2 ? [button("Send", 1)] : [] }
            Tools.standIn = { name, args in
                switch name {
                case "confirm_action": return ToolResult(text: says, isError: says != "approved")
                case PressWhenShown.toolName:
                    let answer = await mail.refusal(args["name"] as? String ?? "")
                    return ToolResult(text: answer, isError: answer != "pressed")
                default: return ToolResult(text: "")
                }
            }
            defer { Tools.standIn = nil }
            let send: [String: Any] = ["tool": PressWhenShown.toolName, "args": ["name": "Send"]]
            let direct = await Tools.call("do_steps", ["steps": [send]])
            #expect(direct.isError && direct.text.contains("confirm_action") && mail.pressed.isEmpty)
            _ = await Tools.call("confirm_action", ["description": "Send the message", "steps": [send]])
            #expect(mail.pressed.count == (says == "approved" ? 1 : 0), "\(says)")
            #expect(await mail.refusal("Send").contains("confirm_action"))   // the yes was for that one time
        }
    }

    @MainActor @Test func theUserComesFirst() async throws {
        let window = PretendWindow { $0.time > 0.5 ? [button("Download", 1)] : [] }
        Task { try? await Task.sleep(for: .milliseconds(200)); ComputerControl.shared.interruptInput() }
        await #expect(throws: CancellationError.self) { try await window.press("Download") }
        let stopped = PretendWindow { _ in [button("Download", 1)] }
        await Tools.$turn.withValue(Agent.shared.turn + 1) { await #expect(throws: CancellationError.self) { try await stopped.press("Download") } }
        #expect(window.pressed.isEmpty && stopped.pressed.isEmpty)
    }

    /// A small window of its own for two seconds: the real picture, the real reader and the real place on the screen, without a click.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2ePressesWhatItSeesInARealWindow() async throws {
        let panel = NSPanel(contentRect: NSRect(x: 80, y: 120, width: 380, height: 150), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let button = NSButton(title: "Download", target: nil, action: nil), other = NSButton(title: "Download later", target: nil, action: nil)
        button.frame = NSRect(x: 40, y: 50, width: 110, height: 30)
        other.frame = NSRect(x: 160, y: 50, width: 150, height: 30)
        button.isHidden = true
        panel.contentView?.addSubview(button)
        panel.contentView?.addSubview(other)
        panel.orderFrontRegardless()
        defer { panel.close() }
        var window = PressWhenShown.Window.front(of: { .current }), pressed: (thing: Thing, at: Date)?, shown = Date.distantPast
        window.list = { [] }
        window.press = { pressed = ($0, Date()) }
        // Another window of the same app behind it has the same button. That one isn't meant.
        let behind = NSPanel(contentRect: NSRect(x: 300, y: 60, width: 380, height: 150), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        behind.isReleasedWhenClosed = false
        behind.level = .floating
        let twin = NSButton(title: "Download", target: nil, action: nil)
        twin.frame = NSRect(x: 220, y: 20, width: 110, height: 30)
        behind.contentView?.addSubview(twin)
        behind.orderFrontRegardless()
        panel.orderFrontRegardless()
        defer { behind.close() }
        PressWhenShown.app = nil
        for round in 1...4 {
            button.isHidden = true
            PressWhenShown.last = nil
            Task { try? await Task.sleep(for: .milliseconds(round == 1 ? 900 : 350)); button.isHidden = false; panel.displayIfNeeded(); shown = Date() }
            _ = try await PressWhenShown.run("Download", seconds: 5, in: window)
            let place = try #require(pressed), frame = WindowLayout.topLeft(panel.convertToScreen(button.convert(button.bounds, to: nil)), primaryHeight: NSScreen.screens[0].frame.height)
            print("seen and pressed \(Int(place.at.timeIntervalSince(shown) * 1000)) ms after it showed up")
            #expect(frame.contains(try #require(place.thing.info.frame).center) && place.at > shown)
            #expect(AppControl.owner(at: frame.center) == getpid())
        }
        // Moved since the last look, and otherwise the same.
        behind.orderOut(nil)
        for origin in [NSPoint(x: 80, y: 120), NSPoint(x: 120, y: 200)] {
            panel.setFrameOrigin(origin)
            try await Task.sleep(for: .milliseconds(200))
            PressWhenShown.last = nil
            _ = try await PressWhenShown.run("Download", seconds: 5, in: window)
            let place = try #require(pressed?.thing.info.frame)
            #expect(WindowLayout.topLeft(panel.convertToScreen(button.convert(button.bounds, to: nil)), primaryHeight: NSScreen.screens[0].frame.height).contains(place.center))
        }
    }
}
