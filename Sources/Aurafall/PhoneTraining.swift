import Foundation

/// Reading aloud into a phone, so that the owner's voice is known through its microphone too. The phone first makes sure that it is its owner who holds it, and the voice
/// has to be like the one recorded at this Mac: nobody else becomes the owner this way. The sentences are forgotten afterwards.
extension PhoneLink {
    func train(_ r: HTTPRequest, _ phone: PairedPhone) async -> PhoneAnswer {
        let check = VoiceCheck.shared, settings = AppSettings.shared
        if r.path == "/v1/voice" {
            return .json(["status": check.isOwnerKnown ? "ready" : "macFirst", "isUsed": settings.onlyMyVoice, "mandarin": settings.readsMandarin,
                          "learning": check.isOn && settings.learnFromRequests,
                          "learnedRequests": check.adaptation.inputs[VoiceAdaptation.phone(phone.id)]?.count ?? 0,
                          "isKnown": check.profiles.contains { $0.guest == nil && $0.isPhone == true && $0.microphone == phone.name }])
        }
        if r.path == "/v1/voice/begin" {
            guard let json = Self.object(r.body), json["owner"] as? Bool == true else { return .error(400, "That request isn't complete.") }
            guard check.isOwnerKnown else { return .json(["status": "macFirst"]) }
            if let mandarin = json["mandarin"] as? Bool { settings.readsMandarin = mandarin }
            let new = VoiceTraining(check, microphone: phone.name, isPhone: true, withMandarin: settings.readsMandarin, used: &settings.readSentences)
            trainings[phone.id] = new
            Task { _ = await check.load() }   // ready by the first sentence
            return .json(["status": "ready", "id": new.id.uuidString, "lessons": new.lessons.count, "sentences": new.all.map { ["text": $0.text, "size": $0.size.rawValue] }])
        }
        guard let training = trainings[phone.id], r.headers["x-training"] == training.id.uuidString, Date().timeIntervalSince(training.began) < Self.trainingLasts else {
            trainings[phone.id] = nil
            return .error(409, "This training is over. Begin again.")
        }
        do {
            if r.path == "/v1/voice/learn" {
                // A busy Mac can need longer for this than a phone waits. Asked again, it's still the same learning, so that no round counts twice.
                let learning = training.learning ?? Task { try await training.learn() }
                training.learning = learning
                switch try await learning.value {
                case .learned: return .json(["status": "ok"])
                case .again(let which): training.learning = nil; return .json(["status": "again", "which": which])
                case .different: return .json(["status": "different"])
                }
            }
            guard let n = r.headers["x-index"].flatMap(Int.init), training.all.indices.contains(n), let sound = Wave.decode(r.body) else { return .error(415, "That recording can't be used. It has to be a WAV file: 16 kHz, mono, 16-bit, up to a minute.") }
            if let trouble = try await training.take(sound, for: n, heard: { [self] in await canHear() ? await hear($0) : nil }) { return .json(["status": "again", "why": trouble.rawValue]) }
            guard n >= training.lessons.count else { return .json(["status": "ok"]) }
            let result = training.test(n)
            return .json(["status": "ok", "now": result.now, "before": result.before])
        } catch {
            NSLog("Aurafall phone: training the voice failed: \(error)")
            trainings[phone.id] = nil
            return .error(503, (error as? ToolError)?.message ?? error.localizedDescription)
        }
    }
    private static let trainingLasts: TimeInterval = 1_800
}
