import AVFoundation
import Foundation
import Testing
@testable import Freefall

@Test func resamplesMicAudioTo16kMono() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
    buffer.frameLength = 48_000
    for ch in 0..<2 {
        for i in 0..<48_000 { buffer.floatChannelData![ch][i] = sin(Float(i) * 2 * .pi * 440 / 48_000) * 0.5 }
    }
    let samples = Parakeet.resample(buffer)
    #expect(abs(samples.count - 16_000) < 200)
    #expect(samples.map(abs).max()! > 0.3)   // signal survives the downmix
}

@Test func framesParakeetRequestsAsJSONLines() throws {
    let samples: [Float] = [0, 0.5, -1, 0.25]
    let line = try #require(Parakeet.requestLine(id: 7, samples: samples))
    #expect(line.last == 0x0A)
    #expect(!line.dropLast().contains(0x0A))
    let obj = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    #expect(obj["id"] as? Int == 7)
    let pcm = try #require(Data(base64Encoded: obj["pcm"] as! String))
    let decoded = pcm.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    #expect(decoded == samples)
}

@MainActor @Test func recognizesSpokenStop() {
    #expect(Voice.isStopCommand("Stop."))
    #expect(!Voice.isStopCommand("stop the music"))
}

/// Real Parakeet run on synthesized speech. Opt-in: FREEFALL_E2E=1 swift test --filter e2eParakeet
@Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_E2E"] == "1"))
func e2eParakeetTranscribesSpeech() async throws {
    let path = "/tmp/ff.aiff"
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-o", path, "open safari and go to apple dot com"]
    try say.run(); say.waitUntilExit()
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let text = await Parakeet.shared.transcribe(Parakeet.resample(buffer))
    print("Parakeet transcript: \(text ?? "nil")")
    #expect(text?.lowercased().contains("safari") == true)
    #expect(text?.lowercased().contains("apple.com") == true)
}
