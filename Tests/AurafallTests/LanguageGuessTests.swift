import Foundation
import Testing
@testable import Aurafall

@Test func theSpokenLanguageIsWorkedOut() {
    #expect(LanguageGuess.pick(mandarin: Heard(text: "Stop", confidence: 0.94)) == .en)
    #expect(LanguageGuess.pick(mandarin: Heard(text: "今天天气怎么样", confidence: 1)) == .zh)
    #expect(LanguageGuess.pick(mandarin: Heard(text: "请打开 Chrome", confidence: 0.8)) == .zh)
    #expect(LanguageGuess.pick(mandarin: Heard()) == .en)
    #expect(LanguageGuess.typed("打开 Safari", last: .en) == .zh)
    #expect(LanguageGuess.typed("open Safari", last: .zh) == .en)
}

@Test func aPreviouslySavedLanguageKeepsThePairing() throws {
    let phone = PairedPhone(id: UUID(), name: "Phone", platform: "android", tokenHash: Data([1]), lastUsed: Date(timeIntervalSince1970: 0), language: .zh)
    let json = String(decoding: try JSONEncoder().encode([phone]), as: UTF8.self)
    let old = json.replacingOccurrences(of: #""language":"zh""#, with: #""language":"yue""#)
    #expect(json != old)
    #expect(try JSONDecoder().decode([PairedPhone].self, from: Data(old.utf8)) == [phone])
}

extension SharedAgentTests {
    @MainActor @Test func aPhoneCanLeaveTheLanguageToTheMac() async throws {
        let scene = try await PhoneScene(), link = scene.link, before = (link.recognize, link.chineseProblem)
        defer { (link.recognize, link.chineseProblem) = before; scene.end() }
        let phone = try scene.pair(), wav = Wave.encode([0.1, 0.1], rate: 16_000)
        link.hear = { _ in "write a poem" }
        link.hearChinese = { _ in "请写一首诗" }
        link.chineseProblem = { nil }
        func record(_ language: String = "auto") async throws -> String? {
            try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-Language": language], wav).json["heard"] as? String
        }
        for (transcript, heard, language) in [("写一首诗", "写一首诗", Language.zh), ("Right a pome", "write a poem", .en), ("能帮我写首诗吗", "能帮我写首诗吗", .zh)] {
            link.recognize = { _ in Heard(text: transcript, confidence: 0.9) }
            #expect(try await record() == heard)
            #expect(PairedPhones().language(of: phone.id) == language)
            scene.claudeReplies("Done.")
        }
        #expect(try await record("yue") == "请写一首诗")
        #expect(PairedPhones().language(of: phone.id) == .zh)
        scene.claudeReplies("Done.")
        // Somebody else in the room doesn't decide on it.
        let owner: [Float] = [0.5]
        link.recognize = { $0 == owner ? Heard() : Heard(text: "写一首诗", confidence: 0.9) }
        link.words = { (try await $1(owner), .owner) }
        #expect(try await record() == "write a poem")
        #expect(PairedPhones().language(of: phone.id) == .en)
        scene.claudeReplies("Done.")
        link.chineseProblem = { "off" }
        #expect(try await record() == "write a poem")
        scene.claudeReplies("Done.")

        // Mandarin can finish after English has started, and its transcript still wins.
        var englishStarted = false
        link.hear = { _ in
            englishStarted = true
            return "write a poem"
        }
        link.chineseProblem = { nil }
        link.recognize = { _ in
            #expect(await AppControl.waitUntil(1) { englishStarted })
            return Heard(text: "写一首诗", confidence: 0.9)
        }
        #expect(try await record() == "写一首诗")
        scene.claudeReplies("Done.")

        // Mandarin can also succeed while the English model is unavailable.
        let canHear = link.canHear
        defer { link.canHear = canHear }
        link.canHear = { false }
        link.recognize = { _ in Heard(text: "写一首诗", confidence: 0.9) }
        #expect(try await record() == "写一首诗")
    }
}
