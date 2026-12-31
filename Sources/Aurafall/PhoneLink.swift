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
    private static let leastAfterName = 4_800   // 0.3 s
    private static let maxText = 4000, maxStreamsEach = 4, speechesKept = 4

    let server = PhoneServer(), tailscale = Tailscale(), direct = DirectLink()
    let phones = PairedPhones()
    let faceID = PhoneUnlock()
    @Published private(set) var connection = Tailscale.State.checking
    @Published private(set) var problem: String?

    /// The phone whose request is being answered; nil when the last one was made at the Mac.
    var origin: UUID? {
        didSet {
            if origin != oldValue { heard = nil }
            streams.indices.forEach { streams[$0].last = nil }   // a new request is news even if it ends just like the last one
            (aside, reply, isUnasked) = (nil, nil, false)
        }
    }
    /// The language of the phone that asked last; English for requests made at the Mac.
    var language: Language { phones.language(of: origin) }
    private var heard: String?
    /// What the phone was told last. Without `speech`, it reads the text itself.
    private var reply: (text: String, speech: String?)? { didSet { unseen = reply?.text; update() } }
    /// Nobody has just asked for that reply, as it comes from a task scheduled earlier. In quiet hours the phone then only shows it.
    private var isUnasked = false
    /// What of that hasn't reached the phone yet, as its app is closed.
    private var unseen: String?

    private static let agentAlertsKey = "pendingAgentAlerts"
    private var agentAlerts: [UUID: [AgentAlert]] = UserDefaults.app.data(forKey: PhoneLink.agentAlertsKey)
        .flatMap { try? JSONDecoder().decode([UUID: [AgentAlert]].self, from: $0) } ?? [:]

    private var ways: AnyCancellable?
    private var speeches: [PhoneSpeech] = []
    private let audio = PhoneAudio()
    private var answers: [String: (at: Date, work: Task<PhoneAnswer, Never>)] = [:]
    private struct Stream { let connection: PhoneConnection, phone: UUID; var last: NSDictionary?, isStuck = false }
    private var streams: [Stream] = []
    private var seq = Int(Date().timeIntervalSince1970 * 1000)   // keeps rising when Aurafall is opened again
    private var session: AnyCancellable?, phonesChange: AnyCancellable?
    private var switching: Task<Void, Never>?, watching: Task<Void, Never>?, pulse: Task<Void, Never>?

    // Tests replace these.
    var hear: ([Float]) async -> String? = { await Dictation.shared.transcribe($0) }
    var words: ([Float], @escaping ([Float]) async throws -> String?) async throws -> (text: String?, who: VoiceCheck.Verdict) = { try await OwnWords(request: VoiceCheck.phone?.id != nil).words(in: $0, by: $1) }
    var mayUnlock: ([Float]) async -> Bool = { await Session.shared.unlocker.mayUnlock($0) }
    var canHear: () async -> Bool = { await Dictation.shared.isLoaded(within: 15) }
    var voice: () -> PhoneSpeech.Reader? = PhoneLink.kokoro
    var hearChinese: ([Float]) async throws -> String = { try await ChineseSpeech.transcribe($0) }
    var chineseProblem: () async -> String? = { await ChineseSpeech.shared.problem() }
    var chineseVoice: () -> PhoneSpeech.Reader? = {
        if NaturalVoice.mandarin.state == .ready, let id = NaturalVoice.mandarinID(chosen: AppSettings.shared.mandarinVoiceID) {
            return { text, part in for try await next in NaturalVoice.mandarin.synthesize(text, voice: id) { part(next) } }
        }
        return ChineseVoice.phoneReader().map { read in { text, part in
            let sound = try await read(text), speed = AppSettings.shared.speechSpeed
            part(try await Task.detached { try Tempo.change(sound, by: speed, rate: ChineseVoice.rate) }.value)
        } }
    }
    /// For phones that leave the language to the Mac.
    var recognize: ([Float]) async throws -> Heard = { try await ChineseSpeech.recognize($0) }

    init() {
        audio.onWords = { [weak self] text, atPause, samples, phone, id in self?.openAhead(text, atPause: atPause, of: samples, from: phone, id: id) }
        audio.onDiscard = { [weak self] _, id in self?.forgetOpened(for: id) }
        phonesChange = phones.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        direct.knows = { [unowned self] device in phones.all.contains { $0.device == device } }
        direct.serve = { [unowned self] wire, device in await server.serve(wire, from: device) }
        ways = direct.objectWillChange.sink { [unowned self] in objectWillChange.send() }
        server.admit = { [unowned self] r, connection in admit(r, connection).mapError { PhoneRefusal(answer: translated($0.answer, for: r)) } }
        server.answer = { [unowned self] r, connection in await answer(r, on: connection).map { translated($0, for: r) } }
    }

    var macName: String { Host.current().localizedName ?? "your Mac" }
    /// What a phone opens to pair, once this Mac can be reached.
    var pairingLink: String? {
        guard let code = phones.code, let ticket = direct.ticket else { return tailscaleLink }
        return "\(AppName.scheme)://pair?link=\(ticket)&code=\(code.text)"
    }
    /// For browsers, and for phones that come through Tailscale.
    var tailscaleLink: String? {
        guard let code = phones.code, connection == .ready, let host = tailscale.host else { return nil }
        return "https://\(host)/#pair=\(code.text)"
    }
    /// Whether a phone could get here now.
    var isReachable: Bool { connection == .ready || direct.state == .ready }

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
        Task { await Dictation.shared.load() }
        Task { await NaturalVoice.shared.load() }
        ChineseSpeech.shared.applySetting()
        Task { await applyDirect() }
        watching = Task {
            while !Task.isCancelled {
                await look().value
                // Phones that know the direct way can do without Tailscale, so then nobody is waiting for it.
                let isNeeded = direct.state != .ready || phones.all.contains { $0.device == nil }
                try? await Task.sleep(for: .seconds(connection != .ready && isNeeded ? 30 : 300))
            }
        }
    }

    private func turnOff() async {
        watching?.cancel()
        close()
        problem = nil
        await direct.stop()
        await tailscale.disconnect()   // even if this server never ran: the address may be left from an earlier time
        connection = .checking
    }

    /// Whether phones may come without Tailscale, as the setting says. That works beside it, so either can stand in for the other.
    func applyDirect() async {
        if server.isRunning, AppSettings.shared.directLink { await direct.start() } else { await direct.stop() }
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
        pulse?.cancel()
        pulse = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.heartbeat))
                guard !Task.isCancelled else { return }
                beat()
            }
        }
    }

    func close() {
        faceID.reset()
        audio.close()
        server.stop()
        ScreenWatch.shared.end()
        pulse?.cancel()
        session = nil
        endItsWork()
        phones.endCode()
        speeches.forEach { $0.cancel() }
        speeches = []
    }

    /// Forgets a phone, closes what it has open and ends what it had asked for.
    func remove(_ id: UUID) {
        if let device = phones.all.first(where: { $0.id == id })?.device { direct.drop(device) }
        audio.discard(id)
        faceID.clear(id)
        phones.remove(id)
        VoiceCheck.shared.forgetAdaptation(on: id)
        followers.remove(id)
        alertClients.remove(id)
        knows[id] = nil
        lastWords[id] = nil
        (interruptions[id], talkedOver[id]) = (nil, nil)
        if agentAlerts.removeValue(forKey: id) != nil { agentAlertsChanged() }
        server.drop(id)
        ScreenWatch.shared.end(id)
        if origin == id { endItsWork() }
        AgentJobs.shared.running.filter { $0.requestedBy == id }.forEach { AgentJobs.shared.cancel($0.id) }
        TaskScheduler.shared.tasks.filter { $0.phone == id }.forEach { TaskScheduler.shared.cancel($0.id) }
    }

    /// Work that outlived its phone would count as asked for at the Mac, where a confirmation goes ahead by itself.
    private func endItsWork() {
        if origin != nil, !Session.shared.isFree || Agent.shared.isChecking { Session.shared.stop() }
        origin = nil
    }

    // MARK: Who may ask what

    /// What can be asked for, and how large its body may be.
    private static let routes: [String: (method: String, limit: Int)] = [
        "/v1/pair": ("POST", 4096), "/v1/say": ("POST", Wave.maxBytes), "/v1/wake": ("POST", Wave.maxBytes), "/v1/confirm": ("POST", 4096), "/v1/stop": ("POST", 4096), "/v1/unpair": ("POST", 4096),
        "/v1/audio": ("POST", 300_000), "/v1/overheard": ("POST", 300_000), "/v1/audio/whole": ("POST", 0), "/v1/called": ("POST", 0), "/v1/scroll": ("POST", 512),
        "/v1/unlock": ("POST", 512),
        "/v1/agent-alert/ack": ("POST", 512),
        "/v1/voice": ("GET", 0), "/v1/voice/begin": ("POST", 512), "/v1/voice/sentence": ("POST", Wave.maxBytes), "/v1/voice/learn": ("POST", 0),
        "/v1/settings": ("GET", 0), "/v1/settings/change": ("POST", 64_000),
        "/v1/events": ("GET", 0), "/v1/state": ("GET", 0), "/v1/screen": ("GET", 0), "/v1/screen/video": ("GET", 0),
    ]
    private static let speechPath = "/v1/speech/"

    private func admit(_ r: HTTPRequest, _ connection: PhoneConnection) -> Result<Int, PhoneRefusal> {
        func refuse(_ status: Int, _ why: String) -> Result<Int, PhoneRefusal> { .failure(PhoneRefusal(answer: .error(status, why))) }
        let here = "127.0.0.1:\(server.port)", name = tailscale.host
        // Another site's page can make its own name lead here, but not change the name it asks for.
        if connection.device == nil {
            guard let host = r.headers["host"]?.lowercased(), host == here || name.map({ host == $0 || host == $0 + ":443" }) == true else {
                return refuse(403, "This address doesn't belong to this Mac.")
            }
        }
        if let origin = r.headers["origin"], origin != "http://" + here, name.map({ origin == "https://" + $0 }) != true { return refuse(403, "Another site can't use this Mac.") }
        // Tailscale marks what comes from the open internet. Aurafall is only for the user's own network.
        guard r.headers["tailscale-funnel-request"] == nil else { return refuse(403, "This Mac can't be used from the open internet.") }
        let isAPI = r.path.hasPrefix("/v1/")
        if isAPI, r.path != "/v1/pair" {
            guard let phone = phone(for: r), connection.device == nil || phone.device == connection.device else { return refuse(401, "This phone isn't paired with this Mac any more.") }
            connection.phone = phone.id
        }
        guard let route = Self.routes[r.path] ?? (r.path.hasPrefix(Self.speechPath) || connection.device == nil && PhoneApp.has(r.path) ? ("GET", 0) : nil) else { return refuse(404, "There is nothing here.") }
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
        if let named = r.headers["x-language"], !isAuto(r) { return Language.requested(named.lowercased()) ?? .en }
        return r.path == "/v1/say" && !isAuto(r) ? .en : phones.language(of: phone(for: r)?.id)
    }

    private func isAuto(_ r: HTTPRequest) -> Bool { r.headers["x-language"]?.lowercased() == "auto" }

    private struct NotReady: Error {}
    /// In auto mode, start English while Mandarin checks the same recording. A confident Mandarin result still wins.
    private func transcribe(_ samples: [Float], in language: Language?) async throws -> String? {
        if let language {
            return if language.isChinese { try await hearChinese(samples) } else { try await transcribeEnglish(samples) }
        }
        let english = Task { try await transcribeEnglish(samples) }
        return try await withTaskCancellationHandler {
            defer { english.cancel() }
            if await chineseProblem() == nil, let mandarin = try? await recognize(samples), LanguageGuess.pick(mandarin: mandarin) == .zh {
                return mandarin.text
            }
            return try await english.value
        } onCancel: { english.cancel() }
    }

    private func transcribeEnglish(_ samples: [Float]) async throws -> String? {
        try Task.checkCancellation()
        guard await canHear() else { throw NotReady() }
        try Task.checkCancellation()
        return await hear(samples)
    }

    private func translated(_ answer: PhoneAnswer, for r: HTTPRequest) -> PhoneAnswer {
        guard answer.status >= 400, let why = Self.object(answer.body)?["error"] as? String else { return answer }
        return .error(answer.status, language(of: r).own(why))
    }

    private func answer(_ r: HTTPRequest, on connection: PhoneConnection) async -> PhoneAnswer? {
        if r.path == "/v1/pair" { return pair(r.body, device: connection.device) }
        guard r.path.hasPrefix("/v1/") else { return PhoneApp.file(r.path) }
        guard let phone = phone(for: r) else { return .error(401, "This phone isn't paired with this Mac any more.") }   // removed while its request was arriving
        // Everything that listens to this recording knows which phone it is from, as a voice sounds different through each.
        let eligible = phone.platform.lowercased() == "ios" && r.path == "/v1/say" && r.headers["x-pause-learning"] == nil &&
            r.headers["x-locked"] == nil && r.headers["x-phone-locked"] == nil &&
            Session.shared.confirmID == nil && !Session.shared.unlocker.isLocked
        return await VoiceCheck.$phone.withValue(PhoneEar(phone.name, id: eligible ? phone.id : nil)) { await answer(r, from: phone, on: connection) }
    }

    private func answer(_ r: HTTPRequest, from phone: PairedPhone, on connection: PhoneConnection) async -> PhoneAnswer? {
        phones.noteUse(of: phone.id)
        switch r.path {
        case "/v1/unlock": return await faceID.answer(r.body, from: phone)
        case "/v1/say": return await say(r, by: phone.id)
        case "/v1/called": return .json(["status": await answers(r)])
        case "/v1/voice", "/v1/voice/begin", "/v1/voice/sentence", "/v1/voice/learn": return await train(r, phone)
        case "/v1/audio":
            let named = isAuto(r) ? nil : language(of: r)
            return audio.append(r, from: phone.id, language: named) { [self] in try await transcribe($0, in: named) }
        case "/v1/audio/whole":
            // Asked in a pause. The phone hears that it is quiet, and only the words tell whether somebody is only thinking.
            guard let id = r.headers["x-request-id"].flatMap(UUID.init), let offset = r.headers["x-offset"].flatMap(Int.init),
                  let preview = audio.preview(of: phone.id, id: id, at: offset), let text = try? await preview.text.value else { return PhoneAudio.missing }
            return .json(["whole": Voice.soundsWhole(text)])
        case "/v1/overheard": return await overheard(r, by: phone.id)
        case "/v1/wake": return await wake(r)
        case "/v1/settings": return await controls(r, on: connection, phone)
        case "/v1/settings/change": return await change(r, by: phone.id)
        case "/v1/events":
            if r.headers["x-agent-alerts"] == "1" { alertClients.insert(phone.id) } else { alertClients.remove(phone.id) }
            await follow(on: connection, phone.id); return nil
        case "/v1/state":
            if phone.id == origin { unseen = nil }
            return .json(numbered(state(for: phone.id)))
        case "/v1/confirm": return confirm(r.body)
        case "/v1/agent-alert/ack":
            guard let id = (Self.object(r.body)?["id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return .error(400, "The alert has no number.")
            }
            acknowledgeAgentAlert(id, for: phone.id)
            return .done
        case "/v1/stop": Session.shared.submit("stop", from: phone.id); return .done
        case "/v1/screen": return if let view = r.headers["x-live"] { await watch(view, r, on: connection, phone) } else { await screen(for: phone.id) }
        case "/v1/screen/video": return await film(r.headers["x-live"] ?? "", on: connection, phone, showsScrolls: r.headers["x-scrolls"] == "1")
        case "/v1/scroll": return await scroll(r, phone)
        case "/v1/unpair":
            connection.phone = nil   // so that this answer still gets through
            remove(phone.id)
            return .done
        default:
            let id = String(r.path.dropFirst(Self.speechPath.count))
            return if id.hasSuffix(Self.partsPath) { await pour(String(id.dropLast(Self.partsPath.count)), after: r.headers["x-from"], packed: r.headers["x-sound"] == "adpcm", telling: r.headers["x-says"] == "1", for: phone.id, on: connection) } else { await speech(id, for: phone.id) }
        }
    }

    /// Reading aloud that goes on, one for each phone. See `PhoneTraining.swift`.
    var trainings: [UUID: VoiceTraining] = [:]

    private func pair(_ body: Data, device: String?) -> PhoneAnswer {
        guard let json = Self.object(body), let code = json["code"] as? String else { return .error(400, "The code is missing.") }
        switch phones.pair(code: code.lowercased(), name: json["name"] as? String ?? "", platform: json["platform"] as? String ?? "", device: device) {
        case .paired(let token, _):
            // A phone that is connected directly may also come through Tailscale, should that ever not work.
            return .json(["token": token, "mac": macName].merging(device != nil && connection == .ready ? tailscale.host.map { ["host": $0] } ?? [:] : [:]) { $1 })
        case .wrongCode: return .error(403, "That code is wrong or too old. Make a new one on your Mac: Aurafall › Settings › Phone.")
        case .tooManyTries: return .error(429, "Too many wrong codes. Make a new one on your Mac: Aurafall › Settings › Phone.")
        }
    }

    // MARK: Requests

    private var lastSaid = Date.distantPast
    /// As long as a phone goes on listening after the last request.
    var isTalkedTo: Bool { Date().timeIntervalSince(lastSaid) < 120 }

    /// The same request never runs twice: a second copy gets the answer to the first, even while that is still being worked out.
    private func say(_ r: HTTPRequest, by phone: UUID) async -> PhoneAnswer {
        guard let id = r.headers["x-request-id"].flatMap(UUID.init) else { return .error(400, "The request has no number.") }
        let key = "\(phone) \(id)"
        answers = answers.filter { Date().timeIntervalSince($0.value.at) < Self.answersKept }
        if let known = answers[key] { return await known.work.value }
        var complete = r
        var preview: PhoneAudio.Preview?
        if r.headers["content-type"] == "audio/x-jarvis-pcm",
           !audio.finish(&complete, from: phone, id: id, preview: &preview) { return PhoneAudio.missing }
        lastSaid = Date()
        let work = Task { await run(complete, by: phone, preview: preview) }
        answers[key] = (Date(), work)
        let answer = await work.value
        if answer.status != 200 { answers[key] = nil }   // nothing was done, so trying again is fine
        return answer
    }

    private static func recording(in r: HTTPRequest) async -> [Float]? { r.headers["content-type"] == "audio/aac" ? await Wave.decodeAAC(r.body) : Wave.decode(r.body) }

    /// A phone that listens by itself thinks it heard "Hey Jarvis". Whether it did, whether that was someone who counts, and whether this Mac heard it as well.
    private func wake(_ r: HTTPRequest) async -> PhoneAnswer {
        guard let samples = await Self.recording(in: r) else { return .error(415, "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.") }
        guard await canHear(), let heard = try? await words(samples, { [self] in await hear($0) }) else { return .error(503, "Your Mac is still getting ready to understand speech. Try again in a minute, or type.") }
        let text = heard.text ?? "", isCertain = r.headers["x-certain"] != nil
        // Bad recordings are misheard, so a phone that is certain is believed.
        // One that only thinks it may have been the name asks often, and people also talk about it. So then somebody has to call it.
        let isNamed = r.headers["x-nearly"] == "1" ? Self.names.contains { $0.rest(of: text) != nil } : isCertain || Self.names.contains { $0.isIn(text) }
        guard !Voice.isGoodbye(text), isNamed else { return .json(["status": "noName"]) }
        guard heard.who != .someoneElse else { return .json(["status": "notYou"]) }
        return .json(["status": await answers(r)])
    }
    /// Who answers to the name. A phone since 3.4 does it itself and only says so; before, this Mac came first.
    private func answers(_ r: HTTPRequest) async -> String {
        guard r.headers["x-answers"] == "1" else { return await isCalledToo() ? "mac" : "yes" }
        phoneAnswers()
        return "yes"
    }
    var phoneAnswers: () -> Void = { Voice.shared.phoneAnswered() }   // tests replace it
    /// Phones only know one name, whatever the Mac's is.
    private static var names: [WakeName] { [WakeName(AppSettings.shared.wakeName), WakeName(WakeName.standard)] }
    var report: ([Float]) async -> (like: Float, needed: Float, isOther: Bool)? = { await VoiceCheck.shared.report(on: $0) }   // tests replace it
    var isCalledToo: () async -> Bool = { await Voice.shared.isCalledToo() }

    /// For the reply that each phone is reading out: what was heard over it so far.
    private var interruptions: [UUID: (speech: String, looks: TalkOver.Interruption)] = [:]
    /// When somebody last stopped a phone's reply that way.
    private var talkedOver: [UUID: Date] = [:]
    /// Somebody seems to talk while a phone reads out a reply. It has taken its own voice out of the sound as well as it can, and here the words tell whether
    /// somebody talks over it, by the same rules as at the Mac. The phone then stops, and what it heard is the beginning of a request.
    private func overheard(_ r: HTTPRequest, by phone: UUID) async -> PhoneAnswer {
        let begun = Date(), speech = r.headers["x-speech"] ?? "", named = isAuto(r) ? nil : language(of: r)
        guard r.headers["content-type"] == "audio/x-jarvis-pcm", r.body.count.isMultiple(of: 2), let samples = Wave.decode(Wave.file(r.body, rate: 16_000)) else { return .error(415, "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.") }
        func saying() -> String {
            let alert = agentAlerts[phone]?.first { $0.id.uuidString == speech }.map { $0.spoken(AgentJobs.shared.ongoing(for: phone)) }
            return speeches.first { $0.id == speech && $0.phone == phone }?.script.text ?? alert ?? reply?.text ?? ""
        }
        guard let heard = try? await words(samples, { [self] in try await transcribe($0, in: named) }), let text = heard.text.map(HeardNames.correct), !text.isEmpty else { return .json(["theirs": false]) }
        let isStop = Session.shared.asksToStop(text), isAddressed = Self.names.contains { $0.isNamedGoodbye(text) || $0.rest(of: text) == "" }
        guard heard.who != .someoneElse || isStop else { return .json(["theirs": false]) }
        // The phone thinks it heard "Hey Jarvis" or "bye". What is left of the reply can sound like that to it, so only the name itself counts.
        if r.headers["x-named"] == "1" { return .json(["theirs": isStop || isAddressed || Self.names.contains { $0.isIn(text) && !$0.isIn(saying()) }]) }
        var looks = interruptions[phone].flatMap { $0.speech == speech ? $0.looks : nil } ?? .init()
        looks.countsSentences = true
        let isTheirs = looks.isReal(Voice.wordsOrCharacters(text), over: Voice.wordsOrCharacters(saying()), isStop: isStop || isAddressed, isSure: r.headers["x-sure"] == "1", begun: begun)
        interruptions[phone] = (speech, looks)
        if isTheirs { talkedOver[phone] = Date() }
        return .json(["theirs": isTheirs])
    }

    /// The recording that something was opened for while it was still going on.
    private var openedFor: UUID?
    /// Opens the apps and sites a request starts with while somebody is still talking to a phone, as `Voice` does at the Mac.
    private func openAhead(_ said: String, atPause: Bool, of samples: [Float], from phone: UUID, id: UUID) {
        let text = Self.unnamed(said)
        func mayOpen() -> Bool {
            let session = Session.shared
            return audio.isGoingOn(phone, id) && session.isFree && !session.startedEarly && session.confirmID == nil && !Voice.isScreenLocked()
                && !(session.micOn && Voice.shared.hasVoiceInProgress) && (openedFor == id || Agent.shared.opened.isEmpty)
        }
        func new() -> [QuickRoute] { QuickRoute.openings(in: text, soFar: atPause, appNamed: AppControl.installedName).filter { !Agent.shared.opened.contains($0) } }
        guard mayOpen(), !ReactionLog.shared.knowsBetter(text), !new().isEmpty else { return }
        Task {
            guard let who = try? await words(samples, { _ in text }).who, who.isObeyed, mayOpen() else { return }
            let places = new()
            guard !places.isEmpty else { return }
            openedFor = id
            Agent.shared.opened += places
            Agent.shared.startOpening(places)
        }
    }
    private func forgetOpened(for id: UUID?) {
        guard let id, openedFor == id else { return }
        openedFor = nil
        Agent.shared.opened = []
    }
    private static func unnamed(_ said: String) -> String {
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        return names.lazy.compactMap { $0.rest(of: said) }.first ?? said
    }

    /// What each phone said last, and whose voice it was. People stop to think, and then the rest comes as a request of its own.
    private var lastWords: [UUID: (text: String, by: String?, ended: Date)] = [:]
    private static let thinks: TimeInterval = 5
    private func goesOn(from phone: UUID, by speaker: String?, begun: Date) -> String? {
        guard let last = lastWords[phone], last.by == speaker, (-1...Self.thinks).contains(begun.timeIntervalSince(last.ended)) else { return nil }
        return "[Said right after \"\(last.text)\", so it may be the rest of that request. If so, do only what is still missing, and answer both together.]"
    }

    private func run(_ r: HTTPRequest, by phone: UUID, preview: PhoneAudio.Preview?) async -> PhoneAnswer {
        let id = r.headers["x-request-id"].flatMap(UUID.init)
        defer { preview?.text.cancel(); forgetOpened(for: id) }
        var observation: VoiceCheck.Observation?
        var said: String
        let came = Date(), isByItself = r.headers["x-by-itself"] != nil
        let ended = r.headers["x-spoken-ago"].flatMap(Int.init).flatMap { (0...600_000).contains($0) ? came.addingTimeInterval(-Double($0) / 1000) : nil }
        var during: ClosedRange<Date>?   // when it was said, if the phone knows
        var language = language(of: r)
        let stopsBefore = Session.shared.stops
        var note: String?, speaker: String?, byOwner = false   // typed words never unlock the Mac: anyone can type on a phone that isn't locked
        switch r.headers["content-type"]?.prefix(while: { $0 != ";" }).lowercased() {
        case "audio/wav", "audio/aac":
            guard let samples = await Self.recording(in: r) else { return .error(415, "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.") }
            during = ended.map { $0.addingTimeInterval(-Double(samples.count) / 16_000)...$0 }
            let named = isAuto(r) ? nil : language
            if named?.isChinese == true, let problem = await chineseProblem() { return .error(503, problem) }
            let who: VoiceCheck.Verdict
            do {
                // Always run the voice check on the complete request. A filtered speaker, a
                // changed language or another word after a pause needs a fresh transcript.
                let heard = try await words(samples) { [self] speech in
                    if let preview, preview.language == named, preview.samples == speech,
                       let text = try? await preview.text.value { return text }
                    return try await transcribe(speech, in: named)
                }
                if heard.who == .owner { observation = VoiceCheck.phone?.observation }
                var text = heard.text ?? ""
                // "Hey Jarvis" in the middle of Mandarin becomes some other word, so then what comes after it is heard on its own.
                if let end = r.headers["x-name-ends"].flatMap(Int.init).map({ min(max($0, 0) * 16, samples.count) }), end > 0, text.unicodeScalars.contains(where: \.properties.isIdeographic),
                   samples.count - end > Self.leastAfterName, let rest = try await words(Array(samples[end...]), { [self] in try await transcribe($0, in: named) }).text { text = rest }
                (said, who, note, speaker) = (text, heard.who, heard.who.note, heard.who.note)
            } catch is NotReady {
                return .error(503, "Your Mac is still getting ready to understand speech. Try again in a minute, or type.")
            } catch {
                NSLog("Aurafall phone: Chinese speech recognition failed: \(error)")
                return .error(503, ChineseSpeech.didNotWork)
            }
            if named == nil { language = said.unicodeScalars.contains(where: \.properties.isIdeographic) ? .zh : .en }
            let session = Session.shared, isWaiting = session.confirmID != nil
            // A no is as harmless as a stop, so both count from anyone.
            if !who.isObeyed, !session.asksToStop(said), !(isWaiting && ConfirmAnswer.quick(said) == .no) {
                var answer: [String: Any] = ["status": "notYou", "heard": ""]
                if let why = await report(samples) { answer.merge(["like": Int((max(0, why.like) * 100).rounded()), "needed": Int((why.needed * 100).rounded()), "other": why.isOther]) { $1 } }
                return .json(answer)
            }
            let asked = Self.names.lazy.compactMap { [said] in $0.rest(of: said) }.first ?? said
            if let request = session.unlocker.isLocked ? Unlock.request(in: asked, anywhere: false) : Unlock.asks(asked) ? asked : nil {
                said = request
                byOwner = await mayUnlock(samples)
                guard session.stops == stopsBefore else { return .json(["status": "stopped", "heard": ""]) }   // said while this was being looked at
            }
            if isWaiting, language.isChinese, Chinese.canBeNoise(said) { return .json(["status": "nothing", "heard": ""]) }   // keeps waiting
        case "application/json":
            guard let text = Self.object(r.body)?["text"] as? String, text.count <= Self.maxText else { return .error(400, "That text is missing or too long.") }
            said = text
            if isAuto(r) { language = LanguageGuess.typed(text, last: language) }
        default: return .error(415, "Only speech or text can be sent.")
        }
        let trimmed = said.trimmingCharacters(in: .whitespacesAndNewlines), unnamed = Self.names.lazy.compactMap { $0.rest(of: trimmed) }.first, text = unnamed ?? trimmed
        knows[phone] = Set((r.headers["x-knows"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        if r.headers["x-parts"] != nil { followers.insert(phone) } else { followers.remove(phone) }
        guard !text.isEmpty else { return .json(["status": "nothing", "heard": ""]) }
        guard phones.contains(phone) else { return .error(401, "This phone isn't paired with this Mac any more.") }   // removed meanwhile
        phones.noteLanguage(language, of: phone)

        let session = Session.shared, isStop = session.asksToStop(text)
        guard isStop || session.stops == stopsBefore else { return .json(["status": "stopped", "heard": ""]) }   // stopped, here or on a phone, while this was still being written down
        if isByItself { conversing.insert(phone) } else { conversing.remove(phone) }
        if let during, !isStop {   // stopping twice does no harm
            switch SaidOnce.shared.hears(text, by: .phone(phone), during: during) {
            case .copy(_, let isLatest):   // the Mac or another phone was quicker
                guard !isByItself, isLatest, answerInstead(on: phone, to: text) else { return .json(["status": "mac", "heard": text]) }
                return .json(["status": "accepted", "heard": text])
            case .more(let done): note = [note, SaidOnce.note(done)].compactMap { $0 }.joined(separator: "\n")
            case .new: break
            }
        }

        // "Wait" over a reply did what it was for, and Claude would only start talking again.
        let isOver = talkedOver.removeValue(forKey: phone).map { Date().timeIntervalSince($0) < 15 } ?? false
        if isOver, session.confirmID == nil, Voice.onlyAsksForQuiet(text) { return .json(["status": "quiet", "heard": text]) }

        // It can take a while to get here. Begun or typed before the question came up, a yes was the answer to something else.
        let began = during?.lowerBound.addingTimeInterval(Self.keptFromBefore) ?? ended, isLate = began.map { $0 < session.confirmAsked } ?? false
        if session.confirmID != nil {
            if isLate, isPlainYes(text) { return .json(["status": "nothing", "heard": ""]) }
            // Whoever is near a locked phone can say "Hi Jarvis", so a yes has to wait for its owner.
            if r.headers["x-locked"] != nil, mayBeYes(text) { return .json(["status": "locked", "heard": text]) }
        }
        if let during { SaidOnce.shared.did(text, by: .phone(phone), during: during) }
        if await settlesConfirm(text, from: phone, isLate: isLate, isLocked: r.headers["x-locked"] != nil) { return .json(["status": "accepted", "heard": text]) }
        if let during {
            if !isStop, let before = goesOn(from: phone, by: speaker, begun: during.lowerBound) { note = [note, before].compactMap { $0 }.joined(separator: "\n") }
            lastWords[phone] = isStop ? nil : (text, speaker, during.upperBound)
        }
        BarController.shared.reveal()   // whoever is at the Mac should see what is going on, and can stop it
        session.isPhoneLocked = r.headers["x-locked"] != nil || r.headers["x-phone-locked"] != nil
        spokenBy = r.headers["content-type"]?.hasPrefix("audio/") == true ? phone : nil
        if spokenBy != nil { TimingLog.shared.spoke(until: during?.upperBound ?? ended ?? came) }
        if !isStop, !isOver, !session.unlocker.isLocked, session.confirmID == nil, !Unlock.asks(text), !Voice.isGoodbye(text) {
            VoiceCheck.shared.accept(observation)
        }
        session.submit(text, from: phone, note: note, byOwner: byOwner, isCalled: unnamed != nil || r.headers["x-called"] != nil)
        heard = text
        update()
        return .json(["status": isStop ? "stopped" : Voice.isGoodbye(text) ? "bye" : "accepted", "heard": text, "leftOut": VoiceCheck.phone?.leftOut == true])
    }

    /// Phones in a conversation, which nobody is holding or touching.
    private var conversing: Set<UUID> = []
    /// When the Mac last took the conversation over from each phone. A new number tells its app to wait for its name again.
    private var handedOver: [UUID: Int] = [:]

    /// The Mac has just heard what a phone sent first, so from now on they are talking to the Mac. Whoever used the phone's button wants it there.
    func isHeardHere(_ ear: SaidOnce.Ear) {
        guard case .phone(let phone) = ear, conversing.contains(phone) else { return }
        handedOver[phone] = max(Int(Date().timeIntervalSince1970 * 1000), (handedOver[phone] ?? 0) + 1)
        // The answer comes here too, unless the phone is already giving it or was asked something.
        let isAsking = switch Session.shared.phase { case .asking, .confirming: true; default: false }
        if origin == phone, reply == nil, !isAsking { origin = nil }
        update()
    }

    /// The Mac was quicker with something said into a phone on purpose, so it isn't done again, but the phone gets the answer. False if the Mac is already giving it.
    private func answerInstead(on phone: UUID, to text: String) -> Bool {
        let session = Session.shared
        guard origin == nil, !Speaker.shared.isSpeaking else { return false }
        if session.phase == .idle {
            guard let told = session.reply, !told.isEmpty else { return false }
            origin = phone
            say(told)
        } else { origin = phone }
        heard = text
        update()
        return true
    }

    /// While the Mac waits, what a phone says is an answer, a new request, or both unclear and asked again. True if the text was only an answer.
    /// A phone that isn't shown what is waiting can't say yes to it, and neither can somebody who began to talk before it was (`isLate`), or who talks to a locked one.
    func settlesConfirm(_ text: String, from phone: UUID, isLate: Bool = false, isLocked: Bool = false) async -> Bool {
        let session = Session.shared
        guard session.confirmID != nil, !session.asksToStop(text) else { return false }
        guard phone == origin else {
            session.resolveConfirm(false)
            return ConfirmAnswer.quick(text) == .no
        }
        if Voice.isGoodbye(text) { session.resolveConfirm(false); return false }
        if let isOnlyAnswer = session.settles(text) { return isOnlyAnswer }
        if isLate || isLocked || session.isReadingAnswer { session.resolveConfirm(false); return false }   // they went on talking, so it was more than an answer
        return await session.settlesOnceUnderstood(text)
    }
    /// Phones send a little of what they heard before they noticed a voice, in seconds.
    private static let keptFromBefore = 0.5

    private func isPlainYes(_ text: String) -> Bool {
        let session = Session.shared
        // "Yes, delete it" is plain only to the strict reading, the one for questions about deleting or money.
        return !session.asksToStop(text) && (session.confirmsTask && TaskAnswer.read(text) == .yes || [false, true].contains { ConfirmAnswer.quick(text, isStrict: $0) == .yes })
    }
    /// On a locked phone, whatever isn't plainly something else could be a yes from anybody.
    private func mayBeYes(_ text: String) -> Bool {
        isPlainYes(text) || !Session.shared.asksToStop(text) && ConfirmAnswer.quick(text) == nil && text.split(separator: " ").count <= 6
    }

    /// The plainest yes. What else people say for it is in `ConfirmAnswer`.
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

    // MARK: Settings

    /// The Mac's settings, see `PhoneControls`: at once, or with `If-None-Match` as soon as they differ; 204 if nothing changes for a while, so that the phone asks again.
    private func controls(_ r: HTTPRequest, on connection: PhoneConnection, _ phone: PairedPhone) async -> PhoneAnswer {
        var isGone = false
        let watcher = Task { if await connection.receive() == nil { isGone = true } }   // whoever closes the page no longer waits
        defer { watcher.cancel() }
        let pages = await PhoneControls.shared.next(after: r.headers["if-none-match"], in: language(of: r)) { isGone || !self.phones.contains(phone.id) }
        guard phones.contains(phone.id) else { return .error(401, "This phone isn't paired with this Mac any more.") }
        return pages.map(PhoneAnswer.json) ?? .done
    }

    /// One change. Like a request, the same one never runs twice.
    private func change(_ r: HTTPRequest, by phone: UUID) async -> PhoneAnswer {
        guard let id = r.headers["x-request-id"].flatMap(UUID.init) else { return .error(400, "The request has no number.") }
        guard let body = Self.object(r.body) else { return .error(400, "That request isn't complete.") }
        let key = "\(phone) \(id)"
        answers = answers.filter { Date().timeIntervalSince($0.value.at) < Self.answersKept }
        if let known = answers[key] { return await known.work.value }
        let language = language(of: r), isLocked = r.headers["x-phone-locked"] != nil || r.headers["x-locked"] != nil
        let work = Task { PhoneAnswer.json(await PhoneControls.shared.change(body, in: language, from: phone, isPhoneLocked: isLocked)) }
        answers[key] = (Date(), work)
        return await work.value
    }

    private func screen(for phone: UUID) async -> PhoneAnswer {
        do {
            let image: Data
            if let standIn = Tools.standIn {
                guard let encoded = await standIn("screenshot", [:]).imageBase64,
                      let decoded = Data(base64Encoded: encoded) else { return .error(503, "Your Mac couldn't take a picture of its screen.") }
                image = decoded
            } else {
                image = try await ScreenCapture.shared.capture(forPhone: true).jpeg
            }
            guard phones.contains(phone) else { return .error(401, "This phone isn't paired with this Mac any more.") }
            return PhoneAnswer(type: "image/jpeg", body: image)
        } catch { return Self.noPicture(error) }
    }

    /// The next picture of the screen, once it isn't the one the phone has; 204 if nothing changes for a while, so that the phone asks again.
    private func watch(_ view: String, _ r: HTTPRequest, on connection: PhoneConnection, _ phone: PairedPhone) async -> PhoneAnswer {
        guard UUID(uuidString: view) != nil else { return .error(400, "The request has no number.") }
        guard !Voice.isScreenLocked() else { return .error(503, "Your Mac is locked") }
        var isGone = false
        let watcher = Task { if await connection.receive() == nil { isGone = true } }   // whoever closes the view no longer waits
        defer { watcher.cancel() }
        do {
            let outcome = try await ScreenWatch.shared.next(after: r.headers["if-none-match"], view: view, phone: phone.id, name: phone.name) { isGone }
            guard phones.contains(phone.id) else { return .error(401, "This phone isn't paired with this Mac any more.") }
            return switch outcome {
            case .picture(let new): PhoneAnswer(type: "image/jpeg", body: new.jpeg, headers: ["ETag": new.tag].merging(ScreenWatch.shared.marks(of: view).shown(by: new.taken).map { ["X-Scroll": "\($0)"] } ?? [:]) { $1 })
            case .unchanged: .done
            case .ended: .error(409, "Somebody at your Mac ended this.")
            }
        } catch { return Self.noPicture(error) }
    }

    /// The screen as video, see `ScreenVideo`. The phone answers while it goes on, which only works over `DirectLink`.
    private func film(_ view: String, on connection: PhoneConnection, _ phone: PairedPhone, showsScrolls: Bool) async -> PhoneAnswer? {
        guard UUID(uuidString: view) != nil else { return .error(400, "The request has no number.") }
        guard !Voice.isScreenLocked() else { return .error(503, "Your Mac is locked") }
        guard ScreenWatch.shared.mayStay(view, phone.id, phone.name) else { return .error(409, "Somebody at your Mac ended this.") }
        let source = ScreenWatch.shared.source(), own = phones.language(of: phone.id)
        do { try await source.check() } catch { return Self.noPicture(error) }
        let video = ScreenVideo(source, noPicture: own.own("Your Mac couldn't take a picture of its screen. It may be locked or asleep."), marks: showsScrolls ? ScreenWatch.shared.marks(of: view) : nil, send: { await connection.send($0, isAnswer: true) }, receive: { await connection.receive() })
        await connection.converse("application/octet-stream", linger: server.deadlines.linger) {
            await video.run { @MainActor [phones] in
                if Voice.isScreenLocked() { return own.own("Your Mac is locked") }
                if !phones.contains(phone.id) { return own.own("This phone isn't paired with this Mac any more.") }
                return ScreenWatch.shared.mayStay(view, phone.id, phone.name) ? nil : own.own("Somebody at your Mac ended this.")
            }
        }
        ScreenWatch.shared.left(view)
        return nil
    }

    /// Scrolls the active window for somebody who watches it: at once, without the AI. Never while a request is worked on, as what it is about to click would move away.
    private func scroll(_ r: HTTPRequest, _ phone: PairedPhone) async -> PhoneAnswer {
        guard let view = r.headers["x-live"], UUID(uuidString: view) != nil, let json = Self.object(r.body), let id = (json["id"] as? Int).flatMap(UInt32.init(exactly:)),
              let pixels = json["by"] as? Int, (-Self.furthestScroll...Self.furthestScroll).contains(pixels), pixels != 0 else { return .error(400, "That request isn't complete.") }
        guard !Voice.isScreenLocked() else { return .error(503, "Your Mac is locked") }
        guard !ScreenWatch.shared.hasEnded(view) else { return .error(409, "Somebody at your Mac ended this.") }
        guard Session.shared.isFree else { return .error(409, "Your Mac is busy with a request. You can scroll once it's done.") }
        guard !ComputerControl.shared.humanIsActive else { return .error(409, "Somebody is using your Mac right now.") }
        do { try await scrollScreen(pixels) } catch ToolError.permission { return .error(503, "Aurafall isn't allowed to scroll yet. On your Mac, turn on Accessibility for it in System Settings.") } catch {
            return .error(409, "There is no window to scroll on your Mac.")
        }
        ScreenWatch.shared.scrolled(id, in: view)
        let way = phone.device.flatMap(direct.way(of:))
        return .json(["way": way == .direct ? "direct" : way == .relay ? "relay" : "tailscale"])
    }
    private static let furthestScroll = 2_000
    /// Tests replace it.
    var scrollScreen: (Int) async throws -> Void = { try await ComputerControl.shared.scrollWatched($0) }

    private static func noPicture(_ error: Error) -> PhoneAnswer {
        if case ToolError.permission = error { return .error(503, "Aurafall isn't allowed to see the screen yet. On your Mac, turn on Screen Recording for it in System Settings.") }
        NSLog("Aurafall phone: no picture of the screen: \(error)")
        return .error(503, "Your Mac couldn't take a picture of its screen. It may be locked or asleep.")
    }

    // MARK: Replies

    /// Tells the phone that asked, instead of saying it aloud at the Mac.
    func say(_ text: String?) {
        guard let phone = origin, let text = (text?.plainText).map(language.own), !text.isWordless else { return }
        let speech = read(text, to: phone)
        speech?.script.onSound = TimingLog.shared.reading()
        speech?.script.end()
        isUnasked = TaskScheduler.shared.isUnasked
        reply = (text, speech?.id)
    }

    private func read(_ text: String, to phone: UUID) -> PhoneSpeech? {
        let isChinese = Language.of(text, expecting: language).isChinese
        guard let voice = isChinese ? chineseVoice() : voice() else { return nil }
        let script = Script(limit: isChinese ? Self.maxSpokenChinese : Self.maxSpoken), speech = PhoneSpeech(script, for: phone, reader: voice)
        script.add(text)
        speeches.append(speech)
        speeches.dropLast(Self.speechesKept).forEach { $0.cancel() }
        speeches = speeches.suffix(Self.speechesKept)
        return speech
    }

    /// Said while the phone still waits for its reply, such as "Just one moment." Its app must not take that for the answer, so it comes separately.
    private var aside: (id: String, text: String, speech: String?)?
    /// What each phone's app can do, from `X-Knows`: `aside`, and `countdown` for a step that goes ahead by itself.
    private var knows: [UUID: Set<String>] = [:]
    /// The phone whose last request was spoken. Whoever types looks at it, and wants no phrase that only fills the wait.
    private var spokenBy: UUID?
    /// Whether the phone that is waiting wants to hear that the Mac is still at it.
    var mayFillIn: Bool { origin.map { $0 == spokenBy && knows[$0]?.contains("aside") == true } ?? false }

    /// Whatever is said about a request goes to where it came from, also this. False if it can't be said now.
    func fillIn(_ text: String) -> Bool {
        guard mayFillIn, reply == nil, let phone = origin, isListening(phone), !QuietHours.isNow() else { return false }   // nobody asked for that
        let speech = read(text, to: phone)
        speech?.script.end()
        aside = (UUID().uuidString, text, speech?.id)
        update()
        return true
    }

    /// Its app is connected, and shows how long is left.
    func showsCountdown(_ phone: UUID) -> Bool { knows[phone]?.contains("countdown") == true && isListening(phone) }

    /// Phones whose app plays a reply as it is made. For any other, `reply` and `speech` only change together, once all is known.
    private var followers: Set<UUID> = []
    private var alertClients: Set<UUID> = []

    /// The first sentences of a reply that Claude is still writing. See `Speaker.begin`.
    func begin(_ text: String) -> Script? {
        guard let phone = origin, followers.contains(phone), !text.isEmpty, let speech = read(text, to: phone) else { return nil }
        speech.script.onSound = TimingLog.shared.reading()
        isUnasked = TaskScheduler.shared.isUnasked
        reply = (text, speech.id)
        return speech.script
    }

    /// All of the text that goes with a speech begun earlier, if the phone is still on it.
    func replyIsWhole(_ text: String, _ script: Script) {
        guard let id = reply?.speech, speeches.contains(where: { $0.id == id && $0.script === script }) else { return }
        reply = (text, id)
    }

    /// A deliberate handoff from the Mac. Never move a pending confirmation.
    @discardableResult func shareLastReply(with id: UUID) -> Bool {
        let session = Session.shared
        guard server.isRunning, phones.contains(id), session.phase == .idle, !session.startedEarly,
              !Agent.shared.isAtWork, !Agent.shared.isChecking, !Voice.isScreenLocked(),
              let text = session.reply, !text.isEmpty else { return false }
        origin = id
        say(text)
        return true
    }

    /// The user has left the Mac, so the phone they used last is told what comes of their last request, and asked for a yes.
    func takeOver() {
        LiveGuide.shared.cancel()
        guard origin == nil, server.isRunning else { return }
        origin = phones.all.max { $0.lastUsed < $1.lastUsed }?.id
    }

    /// Its app is open, so it hears a reply at once.
    func isListening(_ phone: UUID) -> Bool { streams.contains { $0.phone == phone } }

    /// "Should I go ahead?" has been answered, so it is no longer what the phone should show.
    func questionIsOver() { reply = nil }

    /// Alerts belong to the phone that started the job, independently of the current conversation.
    func enqueue(_ alert: AgentAlert, for phone: UUID) {
        guard let paired = phones.all.first(where: { $0.id == phone }) else { return }
        guard paired.platform == "android" || alertClients.contains(phone) else { return tell(alert, to: phone) }
        agentAlerts[phone] = Array(((agentAlerts[phone] ?? []) + [alert]).suffix(24))
        agentAlertsChanged()
    }

    /// Like a reply, once the phone has the one to what it is asking right now. If the user has gone on at the Mac meanwhile, it is told there.
    private func tell(_ alert: AgentAlert, to phone: UUID) {
        Task {
            while origin == phone, !Session.shared.canAnnounceAgentAlert { try? await Task.sleep(for: .milliseconds(150)) }
            guard phones.contains(phone) else { return }
            guard origin == phone else { return AgentJobs.shared.queue(alert, for: nil) }
            // It only shows the last reply, so with its app closed, what it has missed goes along.
            let missed = unseen.map { $0 + " " } ?? "", text = missed + alert.spoken(AgentJobs.shared.ongoing(for: phone))
            AgentAlert.log.notice("\(alert.tag, privacy: .public) sent to the phone as a reply")
            Session.shared.reply = text
            say(text)
            unseen = missed + alert.text   // without what else was still running by then
        }
    }

    private func acknowledgeAgentAlert(_ id: UUID, for phone: UUID) {
        guard let kept = agentAlerts[phone], kept.contains(where: { $0.id == id }) else { return }
        AgentAlert.log.notice("\(id.uuidString.prefix(8), privacy: .public) played on the phone")
        let remaining = kept.filter { $0.id != id }
        agentAlerts[phone] = remaining.isEmpty ? nil : remaining
        agentAlertsChanged()
    }

    private func agentAlertsChanged() {
        if let data = try? JSONEncoder().encode(agentAlerts) { UserDefaults.app.set(data, forKey: Self.agentAlertsKey) }
        update()
    }

    /// Long results, as from background agents, are only read out up to the end of a sentence.
    static func shortened(_ text: String, to limit: Int = maxSpoken) -> String {
        guard text.count > limit else { return text }
        let start = text.prefix(limit)
        return start.lastIndex { ".!?。！？".contains($0) }.map { String(start[...$0]) } ?? String(start)
    }

    static func kokoro() -> PhoneSpeech.Reader? {
        guard NaturalVoice.shared.state == .ready else { return nil }
        let id = NaturalVoice.id(chosen: AppSettings.shared.voiceID) ?? NaturalVoice.voices[0].id
        return { text, part in for try await next in NaturalVoice.shared.synthesize(text, voice: id) { part(next) } }
    }

    /// Waits until the reply has been turned into sound, so the phone can ask for it at once.
    private func speech(_ id: String, for phone: UUID) async -> PhoneAnswer {
        if let wav = await speeches.first(where: { $0.id == id && $0.phone == phone })?.whole() {
            return PhoneAnswer(type: "audio/wav", body: wav)
        }
        if let wav = await alertSpeech(id, for: phone)?.whole() { return PhoneAnswer(type: "audio/wav", body: wav) }
        return .error(404, "That reply is gone.")
    }

    private func alertSpeech(_ id: String, for phone: UUID) -> PhoneSpeech? {
        guard let alert = agentAlerts[phone]?.first(where: { $0.id.uuidString == id }), let read = alert.language.isChinese ? chineseVoice() : voice() else { return nil }
        return PhoneSpeech(Script(alert.spoken(AgentJobs.shared.ongoing(for: phone))), for: phone, reader: read)
    }

    private static let partsPath = "/parts"
    /// The reply while it is still being turned into sound, so that the phone can begin with the first sentence. See `PhoneSpeech.pieces`.
    private func pour(_ id: String, after sent: String?, packed: Bool, telling: Bool, for phone: UUID, on connection: PhoneConnection) async -> PhoneAnswer? {
        guard let start = Int(sent ?? "0"), start >= 0, start % 2 == 0 else { return .error(400, "That request isn't complete.") }
        guard let speech = speeches.first(where: { $0.id == id && $0.phone == phone }) ?? alertSpeech(id, for: phone) else { return .error(404, "That reply is gone.") }
        await connection.pour("application/octet-stream", linger: server.deadlines.linger, speech.pieces(from: start, packed: packed, telling: telling))
        return nil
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
        case .confirming(let what): (phase, label, waiting) = ("confirming", "Waiting for you", session.confirmID.map { id in
            session.confirmNeedsYes ? ["id": id.uuidString, "what": what] : ["id": id.uuidString, "what": what, "secondsLeft": Int(session.confirmRemaining.rounded(.up))]
        })
        case .paused: (phase, label) = ("paused", "Paused while someone uses your Mac")
        case .error: (phase, text) = ("error", reply?.text ?? session.reply)
        }
        if !isMine, question != nil || waiting != nil { label = "Waiting for an answer at the Mac" }
        let own = phones.language(of: phone), shown = question ?? waiting?["what"] as? String ?? text.map(own.own)
        func mine(_ value: Any?) -> Any { isMine ? value ?? NSNull() : NSNull() }
        var state: [String: Any] = ["phase": phase, "label": own.own(label), "lang": mine(shown.map { Language.of($0, expecting: own).rawValue }), "heard": mine(heard), "reply": mine(text.map(own.own)), "question": mine(question), "confirm": mine(waiting), "speech": mine(reply?.speech), "away": Away.shared.isAway, "auto": true]
        if let moved = handedOver[phone] { state["macListens"] = moved }
        // The phone goes by its own clock, so it is quiet too when it can't reach the Mac.
        if let quiet = QuietHours.chosen { state["quiet"] = ["from": quiet.from, "to": quiet.to] }
        if isMine, reply == nil, let aside { state["aside"] = ["id": aside.id, "text": aside.text, "lang": Language.of(aside.text, expecting: own).rawValue, "speech": aside.speech ?? NSNull()] as [String: Any] }
        if isMine, isUnasked { state["unasked"] = true }
        if !QuietHours.isNow(), let alerts = agentAlerts[phone], !alerts.isEmpty {
            state["agentAlerts"] = alerts.map { $0.json(AgentJobs.shared.ongoing(for: phone)) }
            state["agentAlertsReady"] = session.canAnnounceAgentAlert
        }
        return state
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
            if stream.phone == origin { unseen = nil }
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

    static func object(_ body: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}
