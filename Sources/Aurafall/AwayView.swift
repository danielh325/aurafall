import ServiceManagement
import SwiftUI

struct AwaySettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var away = Away.shared
    @ObservedObject var check = AwayCheck.shared
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Leave it running while I'm away", isOn: Binding(get: { away.isOn }, set: { $0 ? turnOn() : away.end() }))
                    .disabled(check.isRunning)
                Text("With the lid closed, your Mac stays awake and unlocked behind a black screen, so Aurafall can keep working for your phone. It can't use your apps on a locked Mac, and yours locks as soon as someone opens the lid or touches it.")
                    .font(.caption).foregroundStyle(.secondary)
                if away.phase == .here { AwayHint(away: away) }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                if let ended = away.ended, !away.isOn {
                    Text("Last ended \(ended.at.formatted(date: .abbreviated, time: .shortened)) because \(ended.why.text).").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Ends by itself") {
                Picker("After", selection: $settings.awayHours) {
                    ForEach([1.0, 2, 4, 8, 12, 24], id: \.self) { Text($0 == 1 ? "1 hour" : "\(Int($0)) hours").tag($0) }
                }
                Picker("Without a charger, when the battery is at", selection: $settings.awayBattery) {
                    ForEach([10, 20, 30, 50], id: \.self) { Text("\($0)%").tag($0) }
                }
                Label("Don't put your Mac in a bag while this is on. It keeps running and can overheat. If it gets too hot, away mode ends and your Mac goes to sleep.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(away.isOn)
            Section("Try it") { AwayCheckView(check: check, isOn: away.isOn) }
            Section("Login") { LoginItem() }
        }
        .formStyle(.grouped)
    }

    private func turnOn() {
        do { try away.start(); problem = nil } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
    }
}

/// What to do next, once away mode is on.
private struct AwayHint: View {
    let away: Away

    var body: some View {
        HStack {
            Text("On. Nothing changes until you close the lid, or don't touch your Mac for \(Int(Away.walkedOff / 60)) minutes.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("I'm leaving now") { away.leave() }
                .help("The screen goes black now. After that, any touch locks your Mac.")
        }
    }
}

struct AwayCheckView: View {
    @ObservedObject var check: AwayCheck
    let isOn: Bool

    var body: some View {
        switch check.step {
        case .closeLid:
            Label("Close the lid now, count to 30, then open it and sign in.", systemImage: "laptopcomputer").font(.headline)
        case .closed:
            Text("The lid is closed. Open it after about 30 seconds.")
        case .done(let lines):
            ForEach(lines, id: \.text) { line in
                Label { Text(line.text) } icon: {
                    Image(systemName: line.good ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(line.good ? .green : .red)
                        .accessibilityLabel(line.good ? "Good" : "Problem")
                }
            }
            button("Try again")
        case .failed(let why):
            Text(why)
            button("Try again")
        case .ready:
            Text("MacBooks differ, so test yours once: close the lid for 30 seconds, open it, sign in, and read here what happened. It takes two screenshots and keeps neither.")
                .font(.caption).foregroundStyle(.secondary)
            button("Try it")
        }
    }

    private func button(_ title: String) -> some View {
        Button(title) { Task { await check.run() } }.disabled(isOn)
    }
}

struct LoginItem: View {
    @State private var status = SMAppService.mainApp.status
    @State private var problem: String?

    var body: some View {
        Toggle("Start Aurafall at login", isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in status = SMAppService.mainApp.status }
        if status == .requiresApproval {
            HStack {
                Text("Waiting for your OK: switch on Aurafall in System Settings › General › Login Items.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
        if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
    }

    private func set(_ on: Bool) {
        do {
            try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            problem = nil
        } catch { problem = "macOS didn't change it: \(error.localizedDescription)" }
        status = SMAppService.mainApp.status
    }
}

/// The small sign in the bar: away mode is on, or it ended while nobody was looking.
struct AwaySign: View {
    @ObservedObject var away = Away.shared
    @State private var seen: Away.Ended?

    var body: some View {
        if away.isOn {
            HStack(spacing: 6) {
                Image(systemName: "figure.walk").foregroundStyle(Brand.coral)
                Text("Away mode: close the lid to go").lineLimit(1)
                Button("Leave now") { away.leave() }.help("The screen goes black now. After that, any touch locks your Mac.")
                Button { away.end() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .help("Turn off away mode").accessibilityLabel("Turn off away mode")
            }
            .modifier(AwayChip())
        } else if let ended = away.ended, ended != seen, ended.why.isNews {
            HStack(spacing: 6) {
                Text("Away mode ended at \(ended.at.formatted(date: .omitted, time: .shortened)) because \(ended.why.text).\(ended.locked ? " Your Mac was locked then, so Aurafall couldn't use your apps." : "")")
                Button { seen = ended } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.help("Clear").accessibilityLabel("Clear")
            }
            .modifier(AwayChip())
        }
    }
}

private struct AwayChip: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: 290)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }
}

extension Away.Reason {
    /// Endings the user didn't cause themselves.
    var isNews: Bool { switch self { case .turnedOff, .opened, .touched, .locked: false; default: true } }
}
