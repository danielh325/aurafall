import Foundation

/// A sentence to read aloud, so that a voice gets known.
struct VoiceSentence: Equatable {
    enum Size: String { case short, medium, long }
    let text: String, size: Size, isMandarin: Bool

    /// Commands, questions, everyday talk, names and numbers, as people say them to it.
    static let english = pool([.short: [
        "Scroll down.", "Open my notes.", "What time is it?", "Turn it up.", "Next page, please.", "Close this window.", "Call Emma back.", "Read that again.", "Play some music.", "Go back.",
        "Thanks, that's all.", "Is it raining?", "Save the file.", "Show my calendar.", "Not that one.", "Try once more.", "Where was I?", "Seven thirty works.", "Send it now.", "Zoom in a little.",
    ], .medium: [
        "Open the calendar and show me next week.", "Can you find the email from my landlord?", "Remind me to water the plants tomorrow.", "What is the fastest way to the airport?",
        "Please make the text on this page bigger.", "Write a short thank you note to Daniel.", "Which bus goes to the science museum?", "Set the volume to about forty percent.",
        "The blue folder is under the kitchen table.", "Search for a quiet hotel near the beach.", "My flight leaves at twenty past nine.", "Did anybody feed the cat this morning?",
        "Put the browser next to my notes.", "Order two coffees and a cheese sandwich.", "How many people live in Portugal?", "I think the meeting moved to Thursday.",
        "Tell Olivia the package has finally arrived.", "Compare these two phones for me, please.", "Let's watch something funny after dinner.", "Copy the last paragraph and paste it here.",
    ], .long: [
        "The morning train was late again, so we walked along the river and talked about our plans for the summer.",
        "Please open my inbox, look for the message about the project, and read me only the part with the dates.",
        "Could you tell me which museum is open on Monday, how much a ticket costs, and whether I have to book it?",
        "Fresh bread, green apples, a bottle of juice and a little cheese would be perfect for our picnic in the park.",
        "When the download is finished, move the file to my desktop, rename it, and close every window I don't need.",
        "My grandmother keeps an old brown jacket behind the door, because she says the weather can never be trusted.",
        "Write to George that I will be about fifteen minutes late, and ask him to order something warm for both of us.",
        "I would like a list of six quick dinners that use chicken, rice and vegetables, and don't take more than half an hour.",
        "After the game everybody jumped into the lake, even though the water was freezing and nobody had brought a towel.",
        "Find the photos from our trip to Vermont, choose the three brightest ones, and put them into a new album.",
        "The teacher explained the question twice, but half of the class was still looking at the snow outside the window.",
        "If the shop on the corner is still open, could you pick up some paper, two pens and a box of matches for me?",
        "She bought a small yellow boat last year, painted it herself, and now she sails around the island every weekend.",
        "Go to the page with my notes from Tuesday, highlight the second point, and add that we need one more week.",
        "There are eighteen chairs in the big room, but only eleven guests have answered, so we can put a few of them away.",
        "Explain to me in simple words how a rainbow appears, and why the colors are always in the same order.",
        "The doctor said I should sleep more, drink less coffee, and go outside for a short walk every single afternoon.",
        "Turn the brightness down, start the timer for twenty five minutes, and don't show me any messages until it ends.",
        "Yesterday we fixed the printer by switching it off, counting to thirty, and switching it back on again.",
        "Victor wants to join the call at quarter to eight, although it will be the middle of the night where he lives.",
    ]], isMandarin: false)

    static let mandarin = pool([.short: ["打开备忘录。", "现在几点了？", "往下滚一点。", "再说一遍。", "放点音乐吧。", "关掉这个窗口。"], .medium: [
        "帮我查一下明天的天气。", "请把这页的字调大一点。", "提醒我下午三点给妈妈打电话。", "这附近有什么好吃的面馆？", "把音量调到百分之四十。", "我觉得会议改到星期四了。",
    ], .long: [
        "今天早上地铁又晚点了，所以我们沿着河边走，一边走一边聊暑假的计划。", "请打开我的邮箱，找到关于项目的那封邮件，只把有日期的部分读给我听。",
        "等文件下载完以后，把它移到桌面上，改个名字，再关掉我不需要的窗口。", "给小王发个消息，说我大概晚十五分钟到，让他先点一些热的东西。",
        "周末我们去公园野餐，带上面包、苹果、果汁，还有一点奶酪就够了。", "请用简单的话告诉我，彩虹是怎么出现的，为什么颜色的顺序总是一样。",
    ]], isMandarin: true)

    private static func pool(_ texts: [Size: [String]], isMandarin: Bool) -> [Size: [VoiceSentence]] {
        texts.reduce(into: [:]) { all, part in all[part.key] = part.value.map { VoiceSentence(text: $0, size: part.key, isMandarin: isMandarin) } }
    }

    /// A round: what to learn from, and what to try it out with afterwards. None of them was in the last rounds (`used`), as long as there are others.
    static func round(withMandarin: Bool, used: inout [String]) -> (lessons: [VoiceSentence], tests: [VoiceSentence]) {
        var taken: [String] = []
        func take(_ size: Size, _ pool: [Size: [VoiceSentence]]) -> VoiceSentence {
            let left = pool[size]!.filter { !taken.contains($0.text) }, one = (left.filter { !used.contains($0.text) }.randomElement() ?? left.randomElement())!
            taken.append(one.text)
            return one
        }
        let sizes: [Size] = [.short, .medium, .long]
        var lessons = (0..<12).map { take(sizes[$0 % 3], english) }
        if withMandarin { lessons += [Size.short, .medium, .long, .medium].map { take($0, mandarin) } }
        let tests = [take(.short, english), take(.medium, english), take(.short, english), withMandarin ? take(.medium, mandarin) : take(.long, english)]
        used = Array((used + taken).suffix(kept))
        return (lessons, tests)
    }
    /// Two rounds. With more, some length would run out.
    private static let kept = 32
}

/// One round of reading aloud, at this Mac or into a phone.
@MainActor
final class VoiceTraining {
    /// What is wrong with a recording, so that only this sentence is read again.
    enum Trouble: String { case quiet, words }
    enum Outcome: Equatable {
        case learned
        /// These don't sound like the others: somebody else, or a noise.
        case again([Int])
        /// So different from the voice recorded at the Mac that it may be somebody else's.
        case different
    }

    let id = UUID(), lessons: [VoiceSentence], tests: [VoiceSentence], guest: String?, microphone: String, isPhone: Bool
    var began = Date()
    /// For a phone: under way, or done.
    var learning: Task<Outcome, any Error>?
    var all: [VoiceSentence] { lessons + tests }
    private let check: VoiceCheck, former: [VoiceCheck.Profile]
    private var sounds: [Int: VoiceCheck.Sentence] = [:], tries: [Int: Int] = [:], repeats = 0

    init(_ check: VoiceCheck, guest: String? = nil, microphone: String, isPhone: Bool = false, withMandarin: Bool, used: inout [String]) {
        (self.check, self.guest, self.microphone, self.isPhone, former) = (check, guest, microphone, isPhone, check.profiles)
        (lessons, tests) = VoiceSentence.round(withMandarin: withMandarin, used: &used)
    }

    /// `heard`: turns it into text; nil if it can't be told. People who are misheard twice only have an accent.
    func take(_ sound: [Float], for n: Int, heard: ([Float]) async -> String?) async throws -> Trouble? {
        let speech = VoiceCheck.stretches(in: sound).reduce(0) { $0 + $1.count }
        guard AudioTap.level(sound) > 0.0005, Double(speech) >= Self.shortest(all[n].size) * Dictation.sampleRate else { return .quiet }
        if !all[n].isMandarin, tries[n, default: 0] < 2, let text = await heard(sound), Self.share(of: all[n].text, in: text) < 0.4 {
            tries[n, default: 0] += 1
            return .words
        }
        sounds[n] = try await check.sentence(sound)
        return nil
    }
    /// So many seconds of speech there have to be, with a tenth on either side.
    static func shortest(_ size: VoiceSentence.Size) -> Double { switch size { case .short: 0.45; case .medium: 1.2; case .long: 2.5 } }

    /// The share of the sentence's words that were heard.
    static func share(of sentence: String, in text: String) -> Double {
        let words = Voice.words(sentence), heard = Set(Voice.words(text))
        return words.isEmpty ? 1 : Double(words.count(where: heard.contains)) / Double(words.count)
    }

    func learn() async throws -> Outcome {
        let said = lessons.indices.compactMap { n in sounds[n].map { (n, $0) } }
        guard said.count == lessons.count || repeats > 1 && said.count >= Self.fewest else { return .again(lessons.indices.filter { sounds[$0] == nil }) }
        let odd = VoiceCheck.odd(among: said.map(\.1)).map { said[$0].0 }
        if odd.count > lessons.count / 3 { throw ToolError.failed("The sentences sounded too different from each other. Is someone else talking, or is it noisy? Please record them again.") }
        if !odd.isEmpty {
            repeats += 1
            odd.forEach { sounds[$0] = nil }
            if repeats <= 2 { return .again(odd) }   // after that it does without them
        }
        let good = said.filter { !odd.contains($0.0) }.map(\.1)
        if isPhone, check.resemblance(of: good) < Self.sameAsAtTheMac { return .different }
        try await check.learn(good, microphone: microphone, guest: guest, isPhone: isPhone, adds: true)
        return .learned
    }
    private static let fewest = 8
    /// Between those of one person and those of two, see `VoiceCheck.phoneMargin`.
    private static let sameAsAtTheMac: Float = 0.4

    /// Whether it knows the voice in a sentence that it hasn't learned from, now and as it was before this round.
    func test(_ n: Int) -> (now: Bool, before: Bool) {
        guard let said = sounds[n] else { return (false, false) }
        let voice = said.voice, seconds = said.seconds, microphone = microphone, isPhone = isPhone, guest = guest
        func isKnown(to profiles: [VoiceCheck.Profile]) -> Bool {
            VoiceCheck.$phone.withValue(isPhone ? PhoneEar(microphone) : nil) { check.likeness(voice, to: guest, among: profiles) >= VoiceCheck.needed(for: seconds) }
        }
        return (isKnown(to: check.profiles), isKnown(to: former))
    }
}

/// The phone whose sound is looked at, and what came of it.
final class PhoneEar: @unchecked Sendable {   // used by one request, on the main actor
    let name: String
    /// Part of what was said was taken for somebody else's words.
    var leftOut = false
    let id: UUID?
    var observation: VoiceCheck.Observation?
    init(_ name: String, id: UUID? = nil) { self.name = name; self.id = id }
}
