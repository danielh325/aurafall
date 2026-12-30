import Foundation

/// One unfinished recording per paired phone. A fragment can prepare a transcript, never submit it.
@MainActor
final class PhoneAudio {
    struct Preview {
        let language: Language?
        let samples: [Float]
        let text: Task<String?, Error>
    }

    private struct Recording {
        let id: UUID
        var bytes = Data()
        var preview: Preview?
        var expiry: Task<Void, Never>?
    }

    private var recordings: [UUID: Recording] = [:]
    private static let limit = Wave.maxSeconds * 32_000

    func discard(_ phone: UUID) {
        let old = recordings.removeValue(forKey: phone)
        old?.expiry?.cancel()
        old?.preview?.text.cancel()
    }

    func close() {
        for phone in Array(recordings.keys) { discard(phone) }
    }

    /// What was said up to a pause, if nothing has been said since.
    func preview(of phone: UUID, id: UUID, at offset: Int) -> Preview? {
        guard let one = recordings[phone], one.id == id, one.bytes.count == offset else { return nil }
        return one.preview
    }

    func append(_ request: HTTPRequest, from phone: UUID, language: Language?,
                transcribe: @escaping ([Float]) async throws -> String?) -> PhoneAnswer {
        guard let id = request.headers["x-request-id"].flatMap(UUID.init),
              let offset = request.headers["x-offset"].flatMap(Int.init),
              !request.body.isEmpty, request.body.count.isMultiple(of: 2) else {
            return .error(400, "Invalid audio fragment.")
        }
        if offset == 0 {
            discard(phone)
            recordings[phone] = Recording(id: id)
        }
        guard var recording = recordings.removeValue(forKey: phone) else { return Self.missing }
        guard recording.id == id, recording.bytes.count == offset,
              request.body.count <= Self.limit - offset else {
            recordings[phone] = recording
            return Self.missing
        }
        recording.expiry?.cancel()
        recording.preview?.text.cancel()
        recording.preview = nil
        recording.bytes.append(request.body)
        if request.headers["x-preview"] == "1",
           let samples = Wave.decode(Wave.file(recording.bytes, rate: 16_000)) {
            recording.preview = Preview(language: language, samples: samples, text: Task { try await transcribe(samples) })
        }
        recording.expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.discard(phone)
        }
        recordings[phone] = recording
        return .done
    }

    static var missing: PhoneAnswer { .error(409, "Send the complete recording.") }

    /// Only the final /say request can claim a recording. The last bytes may still be in flight.
    func finish(_ request: inout HTTPRequest, from phone: UUID, id: UUID, preview: inout Preview?) -> Bool {
        guard let recording = recordings[phone], recording.id == id,
              request.headers["x-offset"].flatMap(Int.init) == recording.bytes.count,
              request.body.count.isMultiple(of: 2),
              request.body.count <= Self.limit - recording.bytes.count else { return false }
        recordings[phone] = nil
        recording.expiry?.cancel()
        request.headers["content-type"] = "audio/wav"
        request.body = Wave.file(recording.bytes + request.body, rate: 16_000)
        preview = recording.preview
        return true
    }
}
