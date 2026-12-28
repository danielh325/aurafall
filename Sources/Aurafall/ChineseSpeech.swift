import AVFoundation
import Speech
import SwiftUI

/// Turns a phone's recordings in Mandarin into text with Apple's SpeechTranscriber. macOS downloads and keeps the model; no audio is sent anywhere.
@MainActor
final class ChineseSpeech: ObservableObject {
    static let shared = ChineseSpeech()
    enum State: Equatable { case off, checking, downloading(Double), ready, failed(String) }

    @Published private(set) var state = State.off
    private var loading: Task<Void, Never>?
    private nonisolated static let locale = Locale(identifier: "zh-CN")
    private nonisolated static func transcriber() -> SpeechTranscriber { SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.transcriptionConfidence]) }

    /// Sentences for the phone; Chinese.sentences has them in Chinese.
    struct Problems { let isOff, isDownloading, hasFailed: String }
    nonisolated static let mandarin = problems("Chinese")
    private nonisolated static func problems(_ name: String) -> Problems {
        Problems(isOff: "Your Mac doesn't understand \(name) yet. On your Mac, turn on “Understand \(name)” in Aurafall › Settings › Phone, or type.",
                 isDownloading: "Your Mac is still downloading what it needs to understand \(name). Try again in a minute, or type.",
                 hasFailed: "Your Mac couldn't download what it needs to understand \(name). On your Mac, click “Try again” in Aurafall › Settings › Phone, or type.")
    }
    nonisolated static let didNotWork = "Your Mac couldn't turn that into text. Say it again, or type."

    /// Does what the setting says, downloading the model the first time.
    func applySetting() {
        NaturalVoice.updateMandarin()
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
            NSLog("Aurafall phone: no Mandarin speech recognition: \(error)")
            return .failed(error.localizedDescription)
        }
    }

    /// Whether what is said at the Mac may be Mandarin.
    var isListening: Bool { AppSettings.shared.understandChinese && state == .ready }
    func pretend(ready: Bool) { state = ready ? .ready : .off }   // for tests
    /// Tests put their own in its place.
    static var hear: ([Float]) async throws -> Heard = { try await recognize($0) }

    /// Why a recording can't be understood now, as a sentence for the phone; nil if it can.
    func problem() async -> String? {
        await AppControl.waitUntil(5) { self.state != .checking }
        let why = Self.mandarin
        return switch state {
        case .ready: nil
        case .off: why.isOff
        case .checking, .downloading: why.isDownloading
        case .failed: why.hasFailed
        }
    }

    /// 16 kHz mono samples in, text out; "" if nobody spoke.
    nonisolated static func transcribe(_ samples: [Float]) async throws -> String { try await recognize(samples).text }

    nonisolated static func recognize(_ samples: [Float]) async throws -> Heard {
        let transcriber = transcriber(), analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]), let sound = buffer(samples, rate: Dictation.sampleRate),
              let converted = Dictation.convert(sound, to: format) else { throw ToolError.failed("the Chinese model isn't there") }
        let text = Task {
            var heard = Heard(), sum = 0.0, count = 0.0
            for try await result in transcriber.results {
                heard.text += String(result.text.characters)
                for run in result.text.runs {
                    guard let confidence = run.transcriptionConfidence else { continue }
                    let length = Double(result.text[run.range].characters.count)
                    sum += confidence * length
                    count += length
                }
            }
            heard.confidence = count > 0 ? sum / count : 0
            return heard
        }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input.yield(AnalyzerInput(buffer: converted))
        input.finish()
        do {
            if let end = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        } catch {
            text.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        var heard = try await withTaskCancellationHandler { try await text.value } onCancel: { text.cancel() }
        heard.text = corrected(heard.text)
        return heard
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

/// The part of Settings › General and › Phone about Chinese.
struct ChineseSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Section {
            ChineseSetting(title: "Understand Chinese", isOn: $settings.understandChinese, speech: .shared)
        } footer: { Hint("Recognizes Mandarin at your Mac and from your phone.", more: "It works out by itself whether you speak Mandarin or English, and answers in the same language. Apple's Mandarin speech model and a natural Mandarin voice (240 MB) are downloaded the first time.") }
    }
}

/// Asked when setting up. Nothing more is to be done for it, here or in System Settings.
struct ChineseQuestion: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: "character.bubble").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("Do you also speak Chinese? 你也说中文吗？").font(.headline)
                    Text("To understand Mandarin and answer in it. Downloads 240 MB.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Do you also speak Chinese?", isOn: $settings.understandChinese).labelsHidden().toggleStyle(.switch)
            }
            .onChange(of: settings.understandChinese) { ChineseSpeech.shared.applySetting() }
            ZStack(alignment: .leading) { ChineseProgress() }.font(.caption).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        }
    }
}

private struct ChineseSetting: View {
    let title: String
    @Binding var isOn: Bool
    @ObservedObject var speech: ChineseSpeech

    var body: some View {
        Toggle(title, isOn: $isOn).onChange(of: isOn) { speech.applySetting() }
        ChineseProgress()
    }
}

/// How far what it takes to understand and speak Chinese has got.
private struct ChineseProgress: View {
    @ObservedObject private var speech = ChineseSpeech.shared
    @ObservedObject private var voice = NaturalVoice.mandarin

    var body: some View {
        switch speech.state {
        case .off: EmptyView()
        case .checking: ProgressView("Getting ready…").controlSize(.small)
        case .downloading(let part): ProgressView("Downloading Apple's speech model…", value: part)
        case .ready:
            switch voice.state {
            case .loading: ProgressView("Getting the Chinese voice (240 MB, once)…").controlSize(.small)
            case .failed:
                HStack {
                    Label("Couldn't get the Chinese voice, so it's the Mac's voice.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember)
                    Spacer()
                    Button("Try again") { NaturalVoice.updateMandarin() }
                }
            case .idle, .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let why):
            HStack {
                Label("Couldn't download it: \(why)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember)
                Spacer()
                Button("Try again") { speech.applySetting() }
            }
        }
    }
}
