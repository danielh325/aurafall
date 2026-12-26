import AVFoundation
import Speech
import SwiftUI

/// Turns a phone's Chinese recordings into text with Apple's SpeechTranscriber. macOS downloads and keeps the model; no audio is sent anywhere.
@MainActor
final class ChineseSpeech: ObservableObject {
    static let shared = ChineseSpeech()
    enum State: Equatable { case off, checking, downloading(Double), ready, failed(String) }

    @Published private(set) var state = State.off
    private var loading: Task<Void, Never>?
    private nonisolated static let locale = Locale(identifier: "zh-CN")
    private nonisolated static func transcriber() -> SpeechTranscriber { SpeechTranscriber(locale: locale, preset: .transcription) }

    // Sentences for the phone; Chinese.sentences has them in Chinese.
    nonisolated static let isOff = "Your Mac doesn't understand Chinese yet. On your Mac, turn on “Understand Chinese” in Aurafall › Settings › Phone, or type."
    nonisolated static let isDownloading = "Your Mac is still downloading what it needs to understand Chinese. Try again in a minute, or type."
    nonisolated static let hasFailed = "Your Mac couldn't download what it needs to understand Chinese. On your Mac, click “Try again” in Aurafall › Settings › Phone, or type."
    nonisolated static let didNotWork = "Your Mac couldn't turn that into text. Say it again, or type."

    /// Does what the setting says, downloading the model the first time.
    func applySetting() {
        guard AppSettings.shared.understandChinese else {
            loading?.cancel()
            (loading, state) = (nil, .off)
            return
        }
        guard loading == nil, state != .ready else { return }
        state = .checking
        loading = Task {
            let result = await load()
            guard !Task.isCancelled else { return }   // switched off meanwhile
            (loading, state) = (nil, result)
        }
    }

    private func load() async -> State {
        do {
            try await AssetInventory.reserve(locale: Self.locale)   // or macOS may remove the model
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber()]) {
                let watching = Task {
                    while !Task.isCancelled {
                        state = .downloading(request.progress.fractionCompleted)
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                }
                defer { watching.cancel() }
                try await withTaskCancellationHandler { try await request.downloadAndInstall() } onCancel: { watching.cancel(); request.progress.cancel() }
            }
            return .ready
        } catch {
            NSLog("Aurafall phone: no Chinese speech recognition: \(error)")
            return .failed(error.localizedDescription)
        }
    }

    /// Why a recording can't be understood now, as a sentence for the phone; nil if it can.
    func problem() async -> String? {
        await AppControl.waitUntil(5) { self.state != .checking }
        return switch state {
        case .ready: nil
        case .off: Self.isOff
        case .checking, .downloading: Self.isDownloading
        case .failed: Self.hasFailed
        }
    }

    /// 16 kHz mono samples in, text out; "" if nobody spoke.
    nonisolated static func transcribe(_ samples: [Float]) async throws -> String {
        let transcriber = transcriber(), analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]), let sound = buffer(samples, rate: Dictation.sampleRate),
              let converted = Dictation.convert(sound, to: format) else { throw ToolError.failed("the Chinese model isn't there") }
        let text = Task { try await transcriber.results.reduce(into: "") { $0 += String($1.text.characters) } }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input.yield(AnalyzerInput(buffer: converted))
        input.finish()
        do {
            if let end = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        } catch {
            text.cancel()
            throw error
        }
        return corrected(try await text.value)
    }

    /// A lone "停一下" (stop) is nearly always heard as "听一下" (listen), which nobody says to a Mac by itself.
    nonisolated static func corrected(_ heard: String) -> String {
        heard.filter { !$0.isPunctuation && !$0.isWhitespace } == "听一下" ? "停一下" : heard.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func buffer(_ samples: [Float], rate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        return buffer
    }
}

/// The part of Settings › Phone about Chinese.
struct ChineseSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var speech = ChineseSpeech.shared

    var body: some View {
        Section("Chinese") {
            Toggle("Understand Chinese", isOn: $settings.understandChinese).onChange(of: settings.understandChinese) { speech.applySetting() }
            Text("For a phone app set to Chinese. Your Mac turns the speech into text itself. macOS downloads Apple's speech model for that the first time.")
                .font(.caption).foregroundStyle(.secondary)
            switch speech.state {
            case .off: EmptyView()
            case .checking: ProgressView("Getting ready…").controlSize(.small)
            case .downloading(let part): ProgressView("Downloading Apple's speech model…", value: part)
            case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let why):
                HStack {
                    Label("Couldn't download it: \(why)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember)
                    Spacer()
                    Button("Try again") { speech.applySetting() }
                }
            }
        }
    }
}
