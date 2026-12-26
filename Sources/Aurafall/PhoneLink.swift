import AppKit
import Combine

/// Lets the user's own paired phones ask for things and hear the answer: the requests in "Phone protocol, version 1" of docs/ecosystem.md.
@MainActor
final class PhoneLink: ObservableObject {
    static let shared = PhoneLink()
    /// How long a phone's request waits for a yes. Nothing goes ahead without one. (Tests wait less.)
    static var confirmSeconds: Double = 120
    static let answersKept: TimeInterval = 10 * 60
    private static let heartbeat: TimeInterval = 15, quickestUpdate: Duration = .milliseconds(80)
    private nonisolated static let maxSpoken = 600, maxSpokenChinese = 200   // about equally long when read out
    private static let maxText = 4000, maxStreamsEach = 4, speechesKept = 4

    let server = PhoneServer(), tailscale = Tailscale()
    let phones = PairedPhones()
    @Published private(set) var connection = Tailscale.State.checking
    @Published private(set) var problem: String?

    /// The phone whose request is being answered; nil when the last one was made at the Mac.
    var origin: UUID? {
        didSet {
            if origin != oldValue { heard = nil }
            streams.indices.forEach { streams[$0].last = nil }   // a new request is news even if it ends just like the last one
            reply = nil
        }
    }
    /// The language of the phone that asked last; English for requests made at the Mac.
    var language: Language { phones.language(of: origin) }
    private var heard: String?
    /// What the phone was told last. Without `speech`, it reads the text itself.
    private var reply: (text: String, speech: String?)? { didSet { update() } }

    private var speeches: [(id: String, phone: UUID, sound: Task<Data?, Never>)] = []
    private var answers: [String: (at: Date, work: Task<PhoneAnswer, Never>)] = [:]
    private struct Stream { let connection: PhoneConnection, phone: UUID; var last: NSDictionary?, isStuck = false }
    private var streams: [Stream] = []
    private var seq = Int(Date().timeIntervalSince1970 * 1000)   // keeps rising when Aurafall is opened again
    private var session: AnyCancellable?, phonesChange: AnyCancellable?
    private var switching: Task<Void, Never>?, watching: Task<Void, Never>?, pulse: Task<Void, Never>?

    // Tests replace these.
    var hear: ([Float]) async -> String? = { await Parakeet.shared.transcribe($0) }
    var whose: ([Float]) async -> VoiceCheck.Verdict = { await VoiceCheck.shared.verdict($0) }
    var canHear: () async -> Bool = { await Parakeet.shared.isLoaded(within: 15) }
    var voice: () -> ((String) async throws -> [Float])? = PhoneLink.kokoro
    var hearChinese: ([Float]) async throws -> String = { try await ChineseSpeech.transcribe($0) }
    var chineseProblem: () async -> String? = { await ChineseSpeech.shared.problem() }
    var chineseVoice: () -> ((String) async throws -> [Float])? = ChineseVoice.reader

    init() {
        phonesChange = phones.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        server.admit = { [unowned self] r, connection in admit(r, connection).mapError { PhoneRefusal(answer: translated($0.answer, for: r)) } }
        server.answer = { [unowned self] r, connection in await answer(r, on: connection).map { translated($0, for: r) } }
    }

    var macName: String { Host.current().localizedName ?? "your Mac" }
    /// What a phone opens to pair, once this Mac can be reached.
    var pairingLink: String? {
        guard connection == .ready, let host = tailscale.host, let code = phones.code else { return nil }
        return "https://\(host)/#pair=\(code.text)"
    }

    // MARK: On and off

    /// Does what the setting says.
    func applySetting() {
        inTurn { if AppSettings.shared.phoneLink { await self.turnOn() } else { await self.turnOff() } }
    }

    /// One change at a time, however quickly the setting is switched, so nothing brings the address up again after it was taken down.
    @discardableResult
    private func inTurn(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let before = switching, task = Task { await before?.value; await work() }
        switching = task
        return task
    }

    private func turnOn() async {
        guard !server.isRunning else { return }
        do { try await open(port: PhoneServer.port) } catch {
            NSLog("Aurafall phone: couldn't listen: \(error)")
            problem = "Another app is using what \(AppName.current) needs for this (port \(PhoneServer.port)). Quit it, then turn this off and on again."
            return
        }
        Task { await Parakeet.shared.load() }
        Task { await NaturalVoice.shared.load() }
        ChineseSpeech.shared.applySetting()
        watching = Task {
            while !Task.isCancelled {
                await look().value
                try? await Task.sleep(for: .seconds(connection == .ready ? 300 : 30))
            }
        }
    }

    private func turnOff() async {
        watching?.cancel()
        close()
        problem = nil
        await tailscale.disconnect()   // even if this server never ran: the address may be left from an earlier time
        connection = .checking
    }

    /// Sees how the connection is doing, and brings it up if it can.
    @discardableResult
    func look() -> Task<Void, Never> {
        inTurn { if self.server.isRunning { self.connection = await self.tailscale.connect() } }
    }

    /// Starts answering phones on this Mac; Tailscale brings them here.
    func open(port: UInt16) async throws {
        try await server.start(port: port)
        problem = nil
        session = Session.shared.objectWillChange.sink { [weak self] in self?.update() }
        pulse = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.heartbeat))
                beat()
            }
        }
    }

    func close() {
        server.stop()
        ScreenWatch.shared.end()
        pulse?.cancel()
        session = nil
        endItsWork()
        phones.endCode()
        speeches.forEach { $0.sound.cancel() }
        speeches = []
    }

    /// Forgets a phone, closes what it has open and ends what it had asked for.
    func remove(_ id: UUID) {
        phones.remove(id)
        server.drop(id)
        ScreenWatch.shared.end(id)
        if origin == id { endItsWork() }
    }

    /// Work that outlived its phone would count as asked for at the Mac, where a confirmation goes ahead by itself.
    private func endItsWork() {
        if origin != nil, !Session.shared.isFree || Agent.shared.isChecking { Session.shared.stop() }
        origin = nil
    }

    // MARK: Who may ask what

    /// What can be asked for, and how large its body may be.
    private static let routes: [String: (method: String, limit: Int)] = [
        "/v1/pair": ("POST", 4096), "/v1/say": ("POST", Wave.maxBytes), "/v1/confirm": ("POST", 4096), "/v1/stop": ("POST", 4096), "/v1/unpair": ("POST", 4096),
        "/v1/events": ("GET", 0), "/v1/state": ("GET", 0), "/v1/screen": ("GET", 0),
    ]
    private static let speechPath = "/v1/speech/"

    private func admit(_ r: HTTPRequest, _ connection: PhoneConnection) -> Result<Int, PhoneRefusal> {
        func refuse(_ status: Int, _ why: String) -> Result<Int, PhoneRefusal> { .failure(PhoneRefusal(answer: .error(status, why))) }
        let here = "127.0.0.1:\(server.port)", name = tailscale.host
        // Another site's page can make its own name lead here, but not change the name it asks for.
        guard let host = r.headers["host"]?.lowercased(), host == here || name.map({ host == $0 || host == $0 + ":443" }) == true else {
            return refuse(403, "This address doesn't belong to this Mac.")
        }
        if let origin = r.headers["origin"], origin != "http://" + here, name.map({ origin == "https://" + $0 }) != true { return refuse(403, "Another site can't use this Mac.") }
        // Tailscale marks what comes from the open internet. Aurafall is only for the user's own network.
        guard r.headers["tailscale-funnel-request"] == nil else { return refuse(403, "This Mac can't be used from the open internet.") }
        let isAPI = r.path.hasPrefix("/v1/")
        if isAPI, r.path != "/v1/pair" {
            guard let phone = phone(for: r) else { return refuse(401, "This phone isn't paired with this Mac any more.") }
            connection.phone = phone.id
        }
        guard let route = Self.routes[r.path] ?? (r.path.hasPrefix(Self.speechPath) || PhoneApp.has(r.path) ? ("GET", 0) : nil) else { return refuse(404, "There is nothing here.") }
        guard r.method == route.method else { return refuse(405, "That can't be done here.") }
        if r.method == "POST", r.headers["x-aurafall"] != "1" { return refuse(403, "Only Aurafall's own app can do this.") }
        return .success(route.limit)
    }

    private func phone(for r: HTTPRequest) -> PairedPhone? {
        guard let sent = r.headers["authorization"], sent.hasPrefix("Bearer ") else { return nil }
        return phones.phone(withToken: String(sent.dropFirst("Bearer ".count)))
    }

    /// The language a request says it is in, else the one its phone spoke last.
    private func language(of r: HTTPRequest) -> Language {
        if let named = r.headers["x-language"] { return Language(rawValue: named.lowercased()) ?? .en }
        return r.path == "/v1/say" ? .en : phones.language(of: phone(for: r)?.id)
    }

    private func translated(_ answer: PhoneAnswer, for r: HTTPRequest) -> PhoneAnswer {
        guard answer.status >= 400, let why = Self.object(answer.body)?["error"] as? String else { return answer }
        return .error(answer.status, language(of: r).own(why))
    }

    private func answer(_ r: HTTPRequest, on connection: PhoneConnection) async -> PhoneAnswer? {
        if r.path == "/v1/pair" { return pair(r.body) }
        guard r.path.hasPrefix("/v1/") else { return PhoneApp.file(r.path) }
        guard let phone = phone(for: r) else { return .error(401, "This phone isn't paired with this Mac any more.") }   // removed while its request was arriving
        phones.noteUse(of: phone.id)
        switch r.path {
        case "/v1/say": return await say(r, by: phone.id)
        case "/v1/events": await follow(on: connection, phone.id); return nil
        case "/v1/state": return .json(numbered(state(for: phone.id)))
        case "/v1/confirm": return confirm(r.body)
        case "/v1/stop": Session.shared.submit("stop", from: phone.id); return .done
        case "/v1/screen": return if let view = r.headers["x-live"] { await watch(view, r, on: connection, phone) } else { await screen(for: phone.id) }
        case "/v1/unpair":
            connection.phone = nil   // so that this answer still gets through
            remove(phone.id)
            return .done
        default: return await speech(String(r.path.dropFirst(Self.speechPath.count)), for: phone.id)
        }
    }

    private func pair(_ body: Data) -> PhoneAnswer {
        guard let json = Self.object(body), let code = json["code"] as? String else { return .error(400, "The code is missing.") }
        switch phones.pair(code: code.lowercased(), name: json["name"] as? String ?? "", platform: json["platform"] as? String ?? "") {
        case .paired(let token, _): return .json(["token": token, "mac": macName])
        case .wrongCode: return .error(403, "That code is wrong or too old. Make a new one on your Mac: Aurafall › Settings › Phone.")
        case .tooManyTries: return .error(429, "Too many wrong codes. Make a new one on your Mac: Aurafall › Settings › Phone.")
        }
    }

    // MARK: Requests

    /// The same request never runs twice: a second copy gets the answer to the first, even while that is still being worked out.
    private func say(_ r: HTTPRequest, by phone: UUID) async -> PhoneAnswer {
        guard let id = r.headers["x-request-id"].flatMap(UUID.init) else { return .error(400, "The request has no number.") }
        let key = "\(phone) \(id)"
        answers = answers.filter { Date().timeIntervalSince($0.value.at) < Self.answersKept }
        if let known = answers[key] { return await known.work.value }
        let work = Task { await run(r, by: phone) }
        answers[key] = (Date(), work)
        let answer = await work.value
        if answer.status != 200 { answers[key] = nil }   // nothing was done, so trying again is fine
        return answer
    }

    private func run(_ r: HTTPRequest, by phone: UUID) async -> PhoneAnswer {
        let said: String, language = language(of: r)
        switch r.headers["content-type"]?.prefix(while: { $0 != ";" }).lowercased() {
        case "audio/wav":
            guard let samples = Wave.decode(r.body) else { return .error(415, "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.") }
            if language == .zh { if let problem = await chineseProblem() { return .error(503, problem) } } else {
                guard await canHear() else { return .error(503, "Your Mac is still getting ready to understand speech. Try again in a minute, or type.") }
            }
            async let who = whose(samples)
            do { said = language == .zh ? try await hearChinese(samples) : await hear(samples) ?? "" } catch {
                NSLog("Aurafall phone: Chinese speech recognition failed: \(error)")
                return .error(503, ChineseSpeech.didNotWork)
            }
            let session = Session.shared, isWaiting = session.confirmID != nil
            // A no is as harmless as a stop, so both count from anyone.
            if await who == .someoneElse, !session.asksToStop(said), !(isWaiting && Self.isNo(said)) { return .json(["status": "notYou", "heard": ""]) }
            if isWaiting, language == .zh, Chinese.canBeNoise(said) { return .json(["status": "nothing", "heard": ""]) }   // keeps waiting
        case "application/json":
            guard let text = Self.object(r.body)?["text"] as? String, text.count <= Self.maxText else { return .error(400, "That text is missing or too long.") }
            said = text
        default: return .error(415, "Only speech or text can be sent.")
        }
        let trimmed = said.trimmingCharacters(in: .whitespacesAndNewlines), text = WakeName(AppSettings.shared.wakeName).rest(of: trimmed) ?? trimmed
        guard !text.isEmpty else { return .json(["status": "nothing", "heard": ""]) }
        guard phones.contains(phone) else { return .error(401, "This phone isn't paired with this Mac any more.") }   // removed meanwhile
        phones.noteLanguage(language, of: phone)

        if settlesConfirm(text, from: phone) { return .json(["status": "accepted", "heard": text]) }
        let session = Session.shared, isStop = session.asksToStop(text)
        BarController.shared.reveal()   // whoever is at the Mac should see what is going on, and can stop it
        session.submit(text, from: phone)
        heard = text
        update()
        return .json(["status": isStop ? "stopped" : "accepted", "heard": text])
    }

    /// While the Mac waits for a yes, anything but a yes is a no, and more than "no" is a new request. True if the text was only an answer.
    /// A phone that isn't shown what is waiting can't say yes to it.
    func settlesConfirm(_ text: String, from phone: UUID? = nil) -> Bool {
        let session = Session.shared
        guard session.confirmID != nil, !session.asksToStop(text) else { return false }
        if session.keepComment(text) { return true }   // "too long" is neither
        let isYes = Self.isYes(text) && (phone == nil || phone == origin)
        session.resolveConfirm(isYes)
        return isYes || Self.isNo(text)
    }

    /// Only a plain yes counts. "Okay" doesn't, as a mere noise can be heard as that.
    static func isYes(_ text: String) -> Bool { Chinese.isYes(text) || isOnly(text, #"yes(?: please)?|(?:yes )?(?:go ahead|do it|send it|continue|confirm|approve)(?: please)?"#) }
    static func isNo(_ text: String) -> Bool { Chinese.isNo(text) || isOnly(text, #"(?:no|nope|don't|cancel|no thanks|no thank you|(?:no )?(?:don't(?: do it| send it)?|cancel(?: it| that)?))"#) }
    private static func isOnly(_ text: String, _ pattern: String) -> Bool {
        let words = text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && $0 != "'" }.joined(separator: " ")
        return words.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    private func confirm(_ body: Data) -> PhoneAnswer {
        guard let json = Self.object(body), let id = json["id"] as? String, let isYes = json["approve"] as? Bool else { return .error(400, "The answer is missing.") }
        guard let waiting = Session.shared.confirmID, waiting.uuidString == id else { return .error(409, "This isn't waiting for an answer any more.") }
        Session.shared.resolveConfirm(isYes)
        return .done
    }

    private func screen(for phone: UUID) async -> PhoneAnswer {
        do {
            let picture = if let standIn = Tools.standIn { await standIn("screenshot", [:]).imageBase64 } else { try await ScreenCapture.shared.capture(forPhone: true).jpegBase64 }
            guard let image = picture.flatMap({ Data(base64Encoded: $0) }) else { return .error(503, "Your Mac couldn't take a picture of its screen.") }
            guard phones.contains(phone) else { return .error(401, "This phone isn't paired with this Mac any more.") }
            return PhoneAnswer(type: "image/jpeg", body: image)
        } catch { return Self.noPicture(error) }
    }

    /// The next picture of the screen, once it isn't the one the phone has; 204 if nothing changes for a while, so that the phone asks again.
    private func watch(_ view: String, _ r: HTTPRequest, on connection: PhoneConnection, _ phone: PairedPhone) async -> PhoneAnswer {
        guard UUID(uuidString: view) != nil else { return .error(400, "The request has no number.") }
        guard !Voice.isScreenLocked() else { return .error(503, "Your Mac is locked") }
        var isGone = false
        Task { if await connection.receive() == nil { isGone = true } }   // whoever closes the view no longer waits
        do {
            let outcome = try await ScreenWatch.shared.next(after: r.headers["if-none-match"], view: view, phone: phone.id, name: phone.name) { isGone }
            guard phones.contains(phone.id) else { return .error(401, "This phone isn't paired with this Mac any more.") }
            return switch outcome {
            case .picture(let new): PhoneAnswer(type: "image/jpeg", body: new.jpeg, headers: ["ETag": new.tag])
            case .unchanged: .done
            case .ended: .error(409, "Somebody at your Mac ended this.")
            }
        } catch { return Self.noPicture(error) }
    }

    private static func noPicture(_ error: Error) -> PhoneAnswer {
        if case ToolError.permission = error { return .error(503, "Aurafall isn't allowed to see the screen yet. On your Mac, turn on Screen Recording for it in System Settings.") }
        NSLog("Aurafall phone: no picture of the screen: \(error)")
        return .error(503, "Your Mac couldn't take a picture of its screen. It may be locked or asleep.")
    }

    // MARK: Replies

    /// Tells the phone that asked, instead of saying it aloud at the Mac.
    func say(_ text: String?) {
        guard let phone = origin, let text = (text?.plainText).map(language.own), !text.isEmpty else { return }
        var speech: String?
        let isChinese = Language.of(text, expecting: language) == .zh
        if let voice = isChinese ? chineseVoice() : voice() {
            let id = UUID().uuidString, spoken = Self.shortened(text, to: isChinese ? Self.maxSpokenChinese : Self.maxSpoken)
            speeches.append((id, phone, Task {
                do { return Wave.encode(try await voice(spoken), rate: Self.speechRate) } catch {
                    if !Task.isCancelled { NSLog("Aurafall phone: no speech, so the phone reads the reply itself: \(error)") }
                    return nil
                }
            }))
            speeches.dropLast(Self.speechesKept).forEach { $0.sound.cancel() }
            speeches = speeches.suffix(Self.speechesKept)
            speech = id
        }
        reply = (text, speech)
    }

    /// The user has left the Mac, so the phone they used last is told what comes of their last request, and asked for a yes.
    func takeOver() {
        guard origin == nil, server.isRunning else { return }
        origin = phones.all.max { $0.lastUsed < $1.lastUsed }?.id
    }

    /// "Should I go ahead?" has been answered, so it is no longer what the phone should show.
    func questionIsOver() { reply = nil }

    /// A background agent has finished. That can wait until the phone has its reply to what it is asking right now.
    func tell(about job: AgentJob) {
        Task {
            repeat { try? await Task.sleep(for: .seconds(1)) } while !Session.shared.isFree
            AgentJobs.shared.show(job)
            Speaker.shared.say(origin == nil ? nil : Session.shared.reply)
        }
    }

    /// Long results, as from background agents, are only read out up to the end of a sentence.
    static func shortened(_ text: String, to limit: Int = maxSpoken) -> String {
        guard text.count > limit else { return text }
        let start = text.prefix(limit)
        return start.lastIndex { ".!?。！？".contains($0) }.map { String(start[...$0]) } ?? String(start)
    }

    private static let speechRate = 24_000
    static func kokoro() -> ((String) async throws -> [Float])? {
        guard NaturalVoice.shared.state == .ready else { return nil }
        let id = NaturalVoice.id(chosen: AppSettings.shared.voiceID) ?? NaturalVoice.voices[0].id
        return { text in
            var samples: [Float] = []
            for try await part in NaturalVoice.shared.synthesize(text, voice: id) { samples += part.samples }
            return samples
        }
    }

    /// Waits until the reply has been turned into sound, so the phone can ask for it at once.
    private func speech(_ id: String, for phone: UUID) async -> PhoneAnswer {
        guard let sound = speeches.first(where: { $0.id == id && $0.phone == phone })?.sound, let wav = await sound.value else { return .error(404, "That reply is gone.") }
        return PhoneAnswer(type: "audio/wav", body: wav)
    }

    // MARK: State

    /// Only the phone that asked sees what it is about. Others see that the Mac is busy.
    func state(for phone: UUID) -> [String: Any] {
        let session = Session.shared, isMine = origin == phone
        var phase = "idle", label = session.statusLabel, question: String?, waiting: [String: Any]?, text = reply?.text
        switch session.phase {
        case .idle, .listening: label = Voice.isScreenLocked() ? "Your Mac is locked" : "Ready"   // then there is little it can do on the screen
        case .thinking: phase = "thinking"
        case .acting: phase = "acting"
        case .asking(let what): (phase, question) = ("asking", what)
        case .confirming(let what): (phase, label, waiting) = ("confirming", "Waiting for you", session.confirmID.map { ["id": $0.uuidString, "what": what] })
        case .paused: (phase, label) = ("paused", "Paused while someone uses your Mac")
        case .error: (phase, text) = ("error", reply?.text ?? session.reply)
        }
        if !isMine, question != nil || waiting != nil { label = "Waiting for an answer at the Mac" }
        let own = phones.language(of: phone), shown = question ?? waiting?["what"] as? String ?? text.map(own.own)
        func mine(_ value: Any?) -> Any { isMine ? value ?? NSNull() : NSNull() }
        return ["phase": phase, "label": own.own(label), "lang": mine(shown.map { Language.of($0, expecting: own).rawValue }), "heard": mine(heard), "reply": mine(text.map(own.own)), "question": mine(question), "confirm": mine(waiting), "speech": mine(reply?.speech), "away": Away.shared.isOn]
    }

    private func numbered(_ state: [String: Any]) -> [String: Any] {
        seq += 1
        return state.merging(["seq": seq]) { $1 }
    }

    private func follow(on connection: PhoneConnection, _ phone: UUID) async {
        streams.filter { $0.phone == phone }.dropLast(Self.maxStreamsEach - 1).forEach { $0.connection.close() }   // left behind by changes of network
        await connection.stream {
            streams.append(Stream(connection: connection, phone: phone))
            push()
        }
        streams.removeAll { $0.connection === connection }
    }

    private var isUpdating = false
    /// Sends what has changed, once things have settled for a moment.
    private func update() {
        guard !isUpdating, !streams.isEmpty else { return }
        isUpdating = true
        Task {
            try? await Task.sleep(for: Self.quickestUpdate)
            isUpdating = false
            push()
        }
    }

    /// A phone that is slow to take an event gets the newest state next, not all those in between.
    private func push() {
        for (i, stream) in streams.enumerated() where !stream.connection.isSending {
            let state = state(for: stream.phone), now = state as NSDictionary
            guard now != stream.last else { continue }
            streams[i].last = now
            guard let data = try? JSONSerialization.data(withJSONObject: numbered(state)) else { continue }
            Task {
                await stream.connection.send(Data("event: state\ndata: ".utf8) + data + Data("\n\n".utf8))
                update()
            }
        }
    }

    /// Shows the phones that the Mac is still there, and gives up on those that no longer take anything.
    private func beat() {
        streams.filter { $0.isStuck && $0.connection.isSending }.forEach { $0.connection.close() }
        for i in streams.indices { streams[i].isStuck = streams[i].connection.isSending }
        for stream in streams where !stream.isStuck { Task { await stream.connection.send(Data(": \n\n".utf8)); update() } }
    }

    private static func object(_ body: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}
