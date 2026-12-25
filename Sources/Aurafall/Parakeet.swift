import AVFoundation
import Foundation

/// Final-pass transcription with NVIDIA Parakeet 0.6B, run by Orca's bundled transcribe-cpp
/// in a long-lived node helper (scripts/stt.mjs) so the 700 MB model loads once.
actor Parakeet {
    static let shared = Parakeet()
    static let sampleRate: Double = 16_000
    private static let requestTimeout: Duration = .seconds(20)

    static let libDir = URL(fileURLWithPath: "/Applications/Orca.app/Contents/Resources/node_modules/transcribe-cpp")
    static let modelURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/orca/speech-models/parakeet-unified-en-0.6b/parakeet-unified-en-0.6b-Q8_0.gguf")

    private var process: Process?
    private var stdin: FileHandle?
    private var ready: [CheckedContinuation<Bool, Never>] = []
    private var isReady = false
    private var pending: [Int: CheckedContinuation<String?, Never>] = [:]
    private var nextID = 0

    /// The helper ships in the app's Resources; `swift run`/tests fall back to the repo copy.
    static var scriptURL: URL? {
        if let url = Bundle.main.url(forResource: "stt", withExtension: "mjs") { return url }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/stt.mjs").standardized
        return FileManager.default.fileExists(atPath: repo.path) ? repo : nil
    }

    static var nodeURL: URL? {
        let fm = FileManager.default
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/node" }
        return (["/opt/homebrew/bin/node", "/usr/local/bin/node"] + path).first { fm.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static var isAvailable: Bool {
        nodeURL != nil && scriptURL != nil && FileManager.default.fileExists(atPath: modelURL.path)
            && FileManager.default.fileExists(atPath: libDir.appendingPathComponent("dist/index.js").path)
    }

    /// Starts the helper ahead of time so the model is warm by the first utterance.
    func warmUp() { _ = launchIfNeeded() }

    /// 16 kHz mono float samples in, text out. nil means use the fallback transcript.
    func transcribe(_ recording: [Float]) async -> String? {
        let samples = Self.trimSilence(recording)
        guard !samples.isEmpty, launchIfNeeded() else { return nil }
        if !isReady {
            guard await withCheckedContinuation({ ready.append($0) }) else { return nil }
        }
        nextID += 1
        let id = nextID
        guard let line = Self.requestLine(id: id, samples: samples), let stdin else { return nil }
        DispatchQueue.global().async { try? stdin.write(contentsOf: line) }   // can be MBs; don't block the actor
        Task { try? await Task.sleep(for: Self.requestTimeout); self.resolve(id, nil) }
        let text = await withCheckedContinuation { pending[id] = $0 }
        return text?.isEmpty == false ? text : nil
    }

    // MARK: - Process plumbing

    private func launchIfNeeded() -> Bool {
        if process?.isRunning == true { return true }
        guard Self.isAvailable, let node = Self.nodeURL, let script = Self.scriptURL else {
            NSLog("Aurafall voice: Parakeet unavailable (needs Orca, node and the model); using Apple's transcript")
            return false
        }
        let p = Process()
        p.executableURL = node
        p.arguments = [script.path, Self.libDir.path, Self.modelURL.path]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in Task { await Parakeet.shared.didExit() } }
        do { try p.run() } catch {
            NSLog("Aurafall voice: couldn't start Parakeet helper: \(error)")
            return false
        }
        process = p
        stdin = input.fileHandleForWriting
        isReady = false
        Task.detached { [handle = output.fileHandleForReading] in
            do {
                for try await line in handle.bytes.lines { await Parakeet.shared.received(line) }
            } catch {}
        }
        return true
    }

    private func received(_ line: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
        if obj["ready"] as? Bool == true {
            isReady = true
            ready.forEach { $0.resume(returning: true) }
            ready = []
        } else if let fatal = obj["fatal"] as? String {
            NSLog("Aurafall voice: Parakeet helper failed: \(fatal)")
        } else if let id = obj["id"] as? Int {
            if let error = obj["error"] as? String { NSLog("Aurafall voice: Parakeet error: \(error)") }
            resolve(id, obj["text"] as? String)
        }
    }

    private func resolve(_ id: Int, _ text: String?) {
        pending.removeValue(forKey: id)?.resume(returning: text)
    }

    private func didExit() {
        process = nil; stdin = nil; isReady = false
        ready.forEach { $0.resume(returning: false) }
        ready = []
        pending.values.forEach { $0.resume(returning: nil) }
        pending = [:]
    }

    /// One newline-terminated JSON request: {"id":n,"pcm":"<base64 little-endian float32>"}.
    static func requestLine(id: Int, samples: [Float]) -> Data? {
        let pcm = samples.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
        guard var data = try? JSONSerialization.data(withJSONObject: ["id": id, "pcm": pcm]) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Only the part with a voice in it: Parakeet takes about 0.1 s for every second, silent or not.
    static func trimSilence(_ samples: [Float]) -> [Float] {
        let window = Int(sampleRate / 50), margin = 15   // 20 ms and 0.3 s
        let levels = stride(from: 0, to: samples.count, by: window).map { start in
            samples[start..<min(start + window, samples.count)].reduce(0) { max($0, abs($1)) }
        }
        guard let peak = levels.max(), let first = levels.firstIndex(where: { $0 > peak * 0.05 }), let last = levels.lastIndex(where: { $0 > peak * 0.05 }) else { return samples }
        return Array(samples[max(0, first - margin) * window..<min((last + margin) * window, samples.count)])
    }

    /// Resamples any PCM buffer to 16 kHz mono float32 samples for the model.
    static func resample(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let out = convert(buffer, to: AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!),
              let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    /// One-shot AVAudioConverter; fine per tap buffer since the converter is cheap to make.
    static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }
}
