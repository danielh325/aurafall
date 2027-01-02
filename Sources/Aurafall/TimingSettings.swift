import SwiftUI
import UniformTypeIdentifiers

/// Part of General: what the timing log has found, the latest requests one by one, and a way to take it along.
struct TimingSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var log = TimingLog.shared
    @State private var all: [TimingLog.Entry] = []
    @State var isOpen = false
    @State private var isDeleting = false
    @State private var news: (text: String, isGood: Bool)?
    private static let atOnce = 20

    var body: some View {
        let summary = TimingLog.summary(all)
        Section {
            Toggle("Keep a timing log", isOn: $settings.timingLog)
            if settings.timingLog || !all.isEmpty {
                Picker("Keep it for", selection: $settings.timingLogDays) { ForEach(TimingLog.spans, id: \.self) { Text("\($0) days").tag($0) } }
                    .onChange(of: settings.timingLogDays) { log.tidy() }
            }
            if !all.isEmpty {
                LabeledContent("Requests", value: summary.tasks.formatted())
                LabeledContent("Done without the AI") { Text(verbatim: (Double(summary.withoutAI) / Double(summary.tasks)).formatted(.percent.precision(.fractionLength(0)))) }
                ProgressView(value: Double(summary.withoutAI), total: Double(summary.tasks))
                    .accessibilityLabel("Done without the AI")
                if let done = summary.untilDone { LabeledContent("Typical time") { Text(verbatim: Self.seconds(done)) } }
                DisclosureGroup("Latest requests", isExpanded: $isOpen) {
                    if isOpen { ForEach(Array(all.suffix(Self.atOnce).reversed().enumerated()), id: \.offset) { row($0.element) } }
                }
                HStack {
                    Button("Export…", action: export)
                    Spacer()
                    Button("Delete log", role: .destructive) { isDeleting = true }
                        .confirmationDialog("Delete the timing log?", isPresented: $isDeleting) {
                            Button("Delete", role: .destructive) { log.deleteAll(); news = nil }
                        }
                }
            }
            if let text = news?.text ?? log.problem.map({ Interface.text($0) }) { Text(verbatim: text).font(.caption).foregroundStyle(news?.isGood == true ? AnyShapeStyle(.green) : AnyShapeStyle(.red)) }
        } header: { Text("Timing log") } footer: {
            Hint("Measures how long each request takes, and which part of it is slow.",
                 more: "It notes the time, the apps and websites, the kinds of steps and how often the AI was asked, but never your words, names or messages. It is encrypted and stays on this Mac. An exported file isn't encrypted.")
        }
        .onAppear(perform: read)
        .onReceive(log.objectWillChange) { DispatchQueue.main.async(execute: read) }
    }

    private func row(_ entry: TimingLog.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: ([entry.time.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(settings.ownLanguage.locale)), Self.way(entry)] + (entry.sites + entry.apps).prefix(2)).joined(separator: " · ")).lineLimit(1)
                Spacer()
                Text(verbatim: entry.done.map(Self.seconds) ?? "").monospacedDigit()
            }
            Text(verbatim: Self.parts(entry).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    static func seconds(_ ms: Int) -> String { tr("\((Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)))) s") }

    static func way(_ entry: TimingLog.Entry) -> String {
        switch entry.route {
        case _ where entry.aiTookOver: tr("The AI had to take over")
        case "built-in command": tr("Built-in command")
        case "saved routine": tr("Saved routine")
        case "task shortcut": tr("Task shortcut")
        case "scheduled": tr("Scheduled task")
        default: tr("With the AI")
        }
    }

    /// Where the time went, as far as it is known.
    static func parts(_ entry: TimingLog.Entry) -> [String] {
        var parts: [String] = []
        if entry.by == "voice" { parts.append(tr("Understood after \(seconds(entry.accepted))")) }
        if let first = entry.firstMove { parts.append(tr("First step at \(seconds(first))")) }
        if !entry.calls.isEmpty { parts.append(tr("AI asked \(entry.calls.count)×, \(seconds(entry.calls.reduce(0) { $0 + $1.wait + ($1.write ?? 0) }))")) }
        if let sound = entry.firstSound { parts.append(tr("First sound at \(seconds(sound))")) }
        if entry.waited > 0 { parts.append(tr("Waited \(seconds(entry.waited)) for you")) }
        if entry.outcome != "done" { parts.append(entry.outcome == "stopped" ? tr("Stopped") : tr("Failed")) }
        return parts
    }

    private func read() { all = log.entries() }

    private func export() {
        let panel = NSSavePanel()
        (panel.nameFieldStringValue, panel.allowedContentTypes) = ("\(AppName.current) timing \(Date().formatted(.iso8601.year().month().day())).json", [.json])
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try log.export().write(to: url, options: .atomic)
            news = (tr("Saved as \(url.lastPathComponent)."), true)
        } catch { news = (error.localizedDescription, false) }
    }
}
