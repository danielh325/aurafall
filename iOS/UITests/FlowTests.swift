import LocalAuthentication
import XCTest
import notify

/// Clicks through the app against the pretend Mac in Android/Jarvis/mock_mac.py, which has to be running. The test report keeps a picture of every screen.
final class FlowTests: XCTestCase {
    private static let mac = "127.0.0.1:47616"
    private static let microphone = FileManager.default.temporaryDirectory.appending(path: "voice.pcm")   // what the app hears instead

    override func setUp() { continueAfterFailure = false }

    @MainActor func testWakePracticeStartsPrivate() async throws {
        let app = try await open()
        app.buttons["More"].tap()
        app.buttons["Teach This iPhone “Hey Jarvis”"].tap()
        let check = app.switches["Check Uncertain Greetings on Mac"].firstMatch
        XCTAssert(check.waitForExistence(timeout: 8))
        XCTAssertEqual(check.value as? String, "0")
        XCTAssert(app.buttons["Record Phrase"].exists)
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 5))
    }

    @MainActor func testHandsFreeWaitsForConsent() async throws {
        let app = try await open()
        let handsFree = app.buttons["Hands-Free"]
        XCTAssert(handsFree.waitForExistence(timeout: 10))
        handsFree.tap()
        let prompt = app.alerts.firstMatch
        XCTAssert(prompt.buttons["Start Listening"].waitForExistence(timeout: 5))
        prompt.buttons["Cancel"].tap()
        XCTAssert(handsFree.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Talk"].exists)
    }

    @MainActor func testHandsFreeRequestFromHomeScreen() async throws {
        let app = try await open(["JARVIS_WORDS": "hey jarvis open chrome"])
        let voice = try Data(contentsOf: Self.microphone)
        try Data().write(to: Self.microphone)
        app.buttons["Hands-Free"].tap()
        app.alerts.buttons["Start Listening"].tap()
        allow("microphone")
        allow("speech recognition")
        XCTAssert(app.buttons["Turn Off Hands-Free"].waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        try voice.write(to: Self.microphone)
        try await Task.sleep(for: .seconds(10))
        try Data().write(to: Self.microphone)
        shoot("island")
        XCTAssertNotEqual(app.state, .runningForeground)
        app.activate()
        XCTAssert(app.staticTexts["Chrome is open."].waitForExistence(timeout: 8))
        app.buttons["Turn Off Hands-Free"].tap()
        XCTAssert(app.buttons["Hands-Free"].waitForExistence(timeout: 5))
    }

    @MainActor func testTyping() async throws {
        let app = try await open()
        app.buttons["Type"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        XCTAssert(app.buttons["Type"].waitForExistence(timeout: 5))   // the keyboard can be pulled away again
        type("Open Chrome", app)
        shoot("typing")
        Self.send(app).tap()
        XCTAssert(app.staticTexts["Chrome is open."].waitForExistence(timeout: 20))
        XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 5))
        shoot("reply")
    }

    @MainActor func testTalkingAndSayingYes() async throws {
        let app = try await open()
        try await askForSomething(app)
        app.buttons["Yes"].tap()
        XCTAssert(app.staticTexts["Sent."].waitForExistence(timeout: 20))
        shoot("sent")
    }

    /// Anybody can talk to a locked iPhone, so a yes only counts in the open app.
    @MainActor func testSayingYesOutsideTheAppDoesNotCount() async throws {
        let app = try await open()
        try await askForSomething(app)
        try await mock("hear", "yes")
        app.buttons["Talk"].tap()
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(6))   // until the Mac has heard it
        expectNoYes(app)
    }

    /// Hands-free goes on listening there.
    @MainActor func testSayingYesHandsFreeOutsideTheAppDoesNotCount() async throws {
        let app = try await open(["JARVIS_WORDS": "hi jarvis yes"]), voice = try Data(contentsOf: Self.microphone)
        try Data().write(to: Self.microphone)   // nobody talks yet
        XCTAssert(app.buttons["Hands-Free"].waitForExistence(timeout: 10))
        app.buttons["Hands-Free"].tap()   // not possible any more once a question waits
        XCTAssert(app.alerts.buttons["Start Listening"].waitForExistence(timeout: 5))
        app.alerts.buttons["Start Listening"].tap()
        allow("microphone")
        allow("speech recognition")
        XCTAssert(app.buttons["Turn Off Hands-Free"].waitForExistence(timeout: 5))
        type("send Sam a message", app)
        Self.send(app).tap()
        XCTAssert(app.buttons["Yes"].waitForExistence(timeout: 10))
        try await mock("hear", "yes")
        XCUIDevice.shared.press(.home)
        try voice.write(to: Self.microphone)
        try await Task.sleep(for: .seconds(14))   // it may first wait out 7 seconds of silence
        try Data().write(to: Self.microphone)   // in the open app it would count
        expectNoYes(app)
    }

    @MainActor private func expectNoYes(_ app: XCUIApplication) {
        app.activate()
        XCTAssert(app.staticTexts["Open the app to say yes."].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Yes"].exists)
        shoot("refused")
        app.buttons["No"].tap()
        XCTAssert(app.buttons["Yes"].waitForNonExistence(timeout: 10))   // or the next test finds the question still open
    }

    @MainActor func testStopping() async throws {
        let app = try await open()
        type("Something slow", app)
        app.keyboards.buttons["Send"].tap()
        XCTAssert(app.buttons["Stop Everything"].waitForExistence(timeout: 5))
        shoot("working")
        app.buttons["Stop Everything"].tap()
        XCTAssert(app.buttons["Stop Everything"].waitForNonExistence(timeout: 4))   // it would have taken 8 seconds
    }

    @MainActor func testACountdownGoesAheadUnlessYouSayNo() async throws {
        let app = try await open(), counts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Goes ahead by itself in")).firstMatch
        type("Send it soon", app)
        app.keyboards.buttons["Send"].tap()
        XCTAssert(counts.waitForExistence(timeout: 10))
        shoot("countdown")
        XCTAssert(app.staticTexts["Sent."].waitForExistence(timeout: 30))
        type("Send it soon", app)
        app.keyboards.buttons["Send"].tap()
        XCTAssert(counts.waitForExistence(timeout: 10))
        app.buttons["No"].tap()
        XCTAssert(app.staticTexts["I didn't send it."].waitForExistence(timeout: 10))
    }

    @MainActor func testLookingAtTheMacsScreen() async throws {
        let app = try await open()
        app.buttons["See Your Mac’s Screen"].tap()
        XCTAssert(app.images["The screen of Test Mac"].waitForExistence(timeout: 20))
        shoot("screen")
        app.buttons["Close"].tap()
        XCTAssert(app.buttons["Type"].waitForExistence(timeout: 10))
    }

    @MainActor func testReadingAlongAndScrollingOnTheMacsScreen() async throws {
        let app = try await open(), device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        app.buttons["See Your Mac’s Screen"].tap()
        XCTAssert(app.images["The screen of Test Mac"].waitForExistence(timeout: 20))
        let captions = app.buttons["Captions"]
        if !captions.isSelected { captions.tap() }
        XCTAssert(captions.isSelected)
        let long = "The build is done. All of the tests pass, and nobody has to do anything else today. Tomorrow there is a new version to look at."
        try await mock("later", long)
        XCTAssert(app.buttons[long].waitForExistence(timeout: 10))
        shoot("captions")
        app.buttons[long].tap()
        shoot("captions-whole")
        device.orientation = .landscapeLeft
        XCTAssert(app.buttons["Scroll down"].waitForExistence(timeout: 10))
        shoot("captions-on-its-side")
        try await mock("scroll", "There is no window to scroll.")
        app.buttons["Scroll down"].tap()
        XCTAssert(app.staticTexts["There is no window to scroll."].waitForExistence(timeout: 10))
        try await mock("scroll", "")
        captions.tap()
        XCTAssert(app.buttons[long].waitForNonExistence(timeout: 10))
    }

    @MainActor func testAlertsArriveWhileTheAppIsClosed() async throws {
        let app = try await open(["JARVIS_NEWS": "1"]), springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.buttons["More"].tap()
        app.buttons["Enable Completion Alerts"].tap()
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label == %@", "Allow")).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCTAssert(app.staticTexts["Completion alerts are on."].waitForExistence(timeout: 10))
        try await mock("alert", "The tests pass.")
        XCUIDevice.shared.press(.home)
        XCTAssert(springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "A task finished on your Mac.")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "The tests pass.")).firstMatch.exists)
        shoot("alert")
        app.terminate()
        app.launch()
        let kept = app.staticTexts["The tests pass."]
        XCTAssert(kept.waitForExistence(timeout: 10))
        app.buttons["Clear Alerts"].tap()
        XCTAssert(kept.waitForNonExistence(timeout: 5))
    }

    @MainActor func testHelpAndRemoving() async throws {
        let app = try await open()
        type("Open Chrome", app)
        Self.send(app).tap()
        XCTAssert(app.staticTexts["Chrome is open."].waitForExistence(timeout: 20))
        app.buttons["More"].tap()
        shoot("menu")
        app.buttons["Help"].tap()
        XCTAssert(app.staticTexts["Talking"].waitForExistence(timeout: 10))
        shoot("help")
        let lately = app.buttons["What Happened Lately"]
        for _ in 0 ..< 6 where !(lately.exists && lately.isHittable) { app.swipeUp(velocity: .slow) }
        lately.tap()
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Request to your Mac'")).firstMatch.waitForExistence(timeout: 5))
        shoot("help-lately")
        app.buttons["Clear"].tap()
        XCTAssert(app.staticTexts["Nothing yet."].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(app.buttons["Close"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        app.buttons["More"].tap()
        app.buttons["Remove This Mac…"].tap()
        XCTAssert(app.buttons["Remove"].waitForExistence(timeout: 10))
        shoot("remove")
        app.buttons["Remove"].tap()
        XCTAssert(app.buttons["Scan Code"].waitForExistence(timeout: 10))
        shoot("connect")
        app.buttons["Practice confirmations"].tap()
        let reply = app.textFields.firstMatch
        XCTAssert(reply.waitForExistence(timeout: 5))
        reply.tap()
        reply.typeText("maybe")
        app.buttons["Check reply"].tap()
        XCTAssert(app.staticTexts["Unclear. Try a clear yes or no."].waitForExistence(timeout: 5))
    }

    @MainActor func testTheMacLearnsTheVoice() async throws {
        try await mock("voice", "ready")
        let app = try await open(["JARVIS_OWNER": "yes"])
        app.buttons["More"].tap()
        app.buttons["Teach Your Mac Your Voice"].tap()
        let begin = app.buttons.matching(NSPredicate(format: "label IN {'Begin', 'Train Again'} AND isEnabled == true")).firstMatch
        XCTAssert(begin.waitForExistence(timeout: 10))
        shoot("voice-before")
        begin.tap()
        XCTAssert(app.staticTexts["Good morning."].waitForExistence(timeout: 10))
        XCTAssert(app.staticTexts["That didn’t sound like this sentence. Please read it once more."].waitForExistence(timeout: 20))
        shoot("voice-sentence")
        app.buttons["Close"].firstMatch.tap()
        XCTAssert(app.alerts.buttons["Keep Going"].waitForExistence(timeout: 5))
        app.alerts.buttons["Keep Going"].tap()
        XCTAssert(app.staticTexts["Your Mac recognized you in 1 of 1 new sentences."].waitForExistence(timeout: 60))
        shoot("voice-over")
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 5))
    }

    @MainActor func testPhoneSettingsAndSearch() async throws {
        let app = try await open()
        openSettings(app)
        page("Live Screen", app).tap()
        XCTAssert(app.staticTexts["Calendar is open."].waitForExistence(timeout: 5))
        let contrast = app.buttons["Contrast"]
        XCTAssert(contrast.waitForExistence(timeout: 5))
        contrast.tap()
        XCTAssert(contrast.isSelected)
        shoot("phone-preview")
        app.buttons["Dark"].tap()
        app.navigationBars["Live Screen"].buttons.firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Face ID")
        let face = page("Face ID", app)
        XCTAssert(face.waitForExistence(timeout: 5))
        XCTAssertFalse(page("Live Screen", app).exists)
        face.tap()
        XCTAssert(app.buttons["Unlock Mac with Face ID"].waitForExistence(timeout: 5))
        shoot("phone-face")
    }

    /// The real question of iOS, on a simulated iPhone with a Home button. The others only have a face.
    @MainActor func testOnlyTheRightFingerCounts() async throws {
        let context = LAContext()
        var token: Int32 = 0
        notify_register_check("com.apple.BiometricKit.enrollmentChanged", &token)
        notify_set_state(token, 1)
        notify_post("com.apple.BiometricKit.enrollmentChanged")
        try await Task.sleep(for: .seconds(1))
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        guard context.biometryType == .touchID else { throw XCTSkip("Needs an iPhone with Touch ID, such as the SE") }

        try await mock("voice", "ready")
        let app = try await open(), sentence = app.staticTexts["Good morning."]
        app.buttons["More"].tap()
        app.buttons["Teach Your Mac Your Voice"].tap()
        let begin = app.buttons.matching(NSPredicate(format: "label IN {'Begin', 'Train Again'} AND isEnabled == true")).firstMatch
        XCTAssert(begin.waitForExistence(timeout: 10))
        for _ in 1...3 where begin.exists {   // iOS gives up if its window takes over 5 s to open, as on a busy Mac
            begin.tap()
            try await Task.sleep(for: .seconds(7))
        }
        XCTAssertFalse(begin.exists, "Touch ID isn't asking, so no finger would be tested")
        shoot("touch-id")
        notify_post("com.apple.BiometricKit_Sim.fingerTouch.nomatch")
        XCTAssertFalse(sentence.waitForExistence(timeout: 4))
        XCTAssertFalse(begin.exists, "A wrong finger may try again")
        shoot("touch-id-wrong")
        notify_post("com.apple.BiometricKit_Sim.fingerTouch.match")
        XCTAssert(sentence.waitForExistence(timeout: 10))
        shoot("touch-id-right")
    }

    @MainActor func testTheMacsSettings() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/jarvis-pages/settings-en.json") else { throw XCTSkip("Write the Mac's settings first, as Android/Jarvis/mock_mac.py says") }
        let app = try await open(["JARVIS_OWNER": "yes"])
        openSettings(app)
        shoot("settings")
        page("Voice and language", app).tap()
        let aloud = app.switches["Read replies aloud"]
        XCTAssert(aloud.waitForExistence(timeout: 5))
        shoot("settings-voice")
        let changed = aloud.value as? String == "1" ? "0" : "1"
        // The outer accessibility element includes the label. Tap the actual switch.
        let toggle = aloud.switches.firstMatch
        if toggle.exists { toggle.tap() } else { aloud.tap() }
        let savedValue = app.switches.matching(NSPredicate(format: "label == %@ AND value == %@", "Read replies aloud", changed)).firstMatch
        XCTAssertTrue(savedValue.waitForExistence(timeout: 10))

        app.terminate()
        app.launch()   // now only the Mac can know what was changed
        openSettings(app)
        page("Voice and language", app).tap()
        XCTAssert(aloud.waitForExistence(timeout: 5))
        XCTAssertEqual(aloud.value as? String, changed)

        app.navigationBars["Voice and language"].buttons.firstMatch.tap()
        let awake = page("Stay awake", app)
        for _ in 0..<3 where !awake.isHittable { app.swipeUp() }
        XCTAssertTrue(awake.waitForExistence(timeout: 5))
        awake.tap()
        app.buttons["Start"].firstMatch.tap()
        XCTAssert(app.staticTexts["Saved."].waitForExistence(timeout: 10))
        shoot("settings-saved")

        app.navigationBars["Stay awake"].buttons.firstMatch.tap()
        let tasks = page("Tasks and shortcuts", app)
        if !tasks.isHittable { app.swipeUp() }
        XCTAssertTrue(tasks.waitForExistence(timeout: 5))
        tasks.tap()
        app.buttons["New task"].firstMatch.tap()
        let start = app.navigationBars["New task"].buttons["Start"]
        XCTAssert(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssert(app.staticTexts["Say what to do."].waitForExistence(timeout: 10))   // and what was filled in is still there
        shoot("settings-form")
        let kinds = [XCUIElement.ElementType.textField, .textView].map(\.rawValue)
        let action = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Do this' AND elementType IN %@", kinds)).firstMatch
        for _ in 0 ..< 4 where !action.isHittable { app.swipeUp(velocity: .slow) }
        action.tap()
        action.typeText("Open Mail")
        start.tap()
        XCTAssert(app.staticTexts["Saved."].waitForExistence(timeout: 10))
        XCTAssertFalse(start.exists)
    }

    @MainActor private func openSettings(_ app: XCUIApplication) {
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        app.buttons["More"].tap()
        app.buttons["jarvis.settings"].tap()
        XCTAssert(page("Voice and language", app).waitForExistence(timeout: 15))
    }

    @MainActor private func page(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Opens the app, connected to the pretend Mac. Instead of the microphone it hears somebody talk for a second and a half.
    @MainActor private func open(_ environment: [String: String] = [:]) async throws -> XCUIApplication {
        do { try await mock("hear", "open chrome") } catch { throw XCTSkip("Start the pretend Mac first: python3 Android/Jarvis/mock_mac.py") }
        let voice = (0 ..< 24_000).map { i -> Int16 in
            let t = Double(i) / 16_000
            return Int16(sin(t * 1_382) * 5_000 * (0.6 + 0.4 * sin(t * 10)))
        }
        try voice.withUnsafeBytes { try Data($0).write(to: Self.microphone) }
        let app = XCUIApplication()
        app.launchEnvironment["JARVIS_HEARS"] = Self.microphone.path
        app.launchEnvironment.merge(environment) { $1 }
        app.launch()
        app.terminate()
        app.launch()   // the first time iOS may have been quicker, to update an old Live Activity, and then it would hear the real microphone
        if !app.buttons["Talk"].waitForExistence(timeout: 3) {
            app.open(URL(string: "jarvis://pair?host=\(Self.mac)&code=Ab3dE6gH9k")!)
            XCTAssert(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Anthropic")).firstMatch.waitForExistence(timeout: 5))
            app.alerts.buttons["Agree and Connect"].tap()
            XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 10))
        }
        return app
    }

    /// Asks for something by voice that the Mac only does after a yes.
    @MainActor private func askForSomething(_ app: XCUIApplication) async throws {
        try await mock("hear", "send Sam a message")
        app.buttons["Talk"].tap()
        allow("microphone")
        shoot("listening")
        XCTAssert(app.buttons["Yes"].waitForExistence(timeout: 30))   // it noticed by itself that nobody talks any more
        shoot("confirm")
    }

    /// iOS only asks the first time.
    @MainActor private func allow(_ what: String) {
        // iOS can expose the same permission button as both parent and child.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .alerts.matching(NSPredicate(format: "label CONTAINS[c] %@", what))
            .buttons.matching(NSPredicate(format: "label == %@", "Allow")).firstMatch
        if allow.waitForExistence(timeout: 5) {
            shoot(what)
            allow.tap()
        }
    }

    @MainActor private func type(_ words: String, _ app: XCUIApplication) {
        app.buttons["Type"].tap()
        for _ in 1 ... 5 {   // the keyboard of a simulator that has only just started misses them
            app.typeText(words)
            if Self.send(app).wait(for: \.isEnabled, toEqual: true, timeout: 3) { return }
        }
    }

    /// The app's own button. The keyboard has a key with the same name, which is always enabled.
    @MainActor private static func send(_ app: XCUIApplication) -> XCUIElement { app.buttons["arrow.up"] }

    private func mock(_ what: String, _ value: String) async throws {
        var request = URLRequest(url: URL(string: "http://\(Self.mac)/mock/\(what)")!)
        request.httpMethod = "POST"
        request.httpBody = Data(value.utf8)
        _ = try await URLSession.shared.data(for: request)
    }

    @MainActor private func shoot(_ name: String) {
        Thread.sleep(forTimeInterval: 1)   // until nothing moves any more
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
