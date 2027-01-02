import ServiceManagement
import SwiftUI

/// How the time that is left is written.
enum AwakeTime {
    /// 1:42:10, for something that counts down.
    static func clock(_ left: TimeInterval) -> String {
        let seconds = Int(left.rounded(.up))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    /// 1 h 43 min, for a menu that doesn't.
    static func short(_ left: TimeInterval) -> String {
        let minutes = max(1, Int((left / 60).rounded(.up)))
        return [minutes >= 60 ? "\(minutes / 60) h" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }
}

/// The time that is left, counting down.
private struct Countdown: View {
    @ObservedObject var away: Away

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(away.timeLeft.map { tr("\(AwakeTime.clock($0)) left") } ?? tr("No time limit")).monospacedDigit()
        }
    }
}

struct StayAwakeSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var away = Away.shared
    @ObservedObject var check = AwayCheck.shared
    @State private var problem: String?
    @State private var isCustom = false

    static let times = [30, 60, 120, 240, 480, 0], batteries = [10, 20, 30, 50]

    var body: some View {
        Form {
            SettingsNote(.awake, "Use this for unattended tasks. Keep your Mac somewhere secure because the screen can stay unlocked.")
            Section {
                Group {
                    Picker("For", selection: Binding(get: { isCustom || !Self.times.contains(settings.awakeMinutes) ? -1 : settings.awakeMinutes }, set: { choose($0) })) {
                        ForEach(Self.times, id: \.self) { Text($0 == 0 ? tr("No limit") : Interface.time($0)).tag($0) }
                        Text("Custom").tag(-1)
                    }
                    if isCustom || !Self.times.contains(settings.awakeMinutes) {
                        LabeledContent("Custom time") {
                            HStack(spacing: 4) {
                                TextField("Hours", value: part(\.hours), format: .number).frame(width: 44).labelsHidden().accessibilityLabel("Hours")
                                Text("h")
                                TextField("Minutes", value: part(\.minutes), format: .number).frame(width: 44).labelsHidden().accessibilityLabel("Minutes")
                                Text("min")
                            }
                            .multilineTextAlignment(.trailing)
                        }
                    }
                    Toggle("Keep running when I close the lid", isOn: $settings.awakeWithLidClosed)
                    if settings.awakeWithLidClosed { Hint("Locks when the lid is opened. Don't put it in a bag, it can overheat.", more: "Closing the lid turns off the Mac's own microphone. With AirPods or another one connected, your recorded voice can still wake it by name.", icon: "exclamationmark.triangle") }
                    Toggle("Black screen when I start", isOn: $settings.awakeBlackScreen)
                    if settings.awakeBlackScreen { Hint("Goes black at once. After \(Int(Away.startGrace)) seconds, any touch locks your Mac.", more: "You then sign in as usual, and Stay awake is over.") }
                }
                .disabled(away.isOn)
                HStack {
                    if away.isOn {
                        Countdown(away: away).font(.title3.weight(.semibold))
                        Spacer()
                        if away.timeLeft != nil { Button("+30 min") { away.extend(minutes: 30) } }
                        Button("Stop") { away.end() }.buttonStyle(.glassProminent)
                    } else {
                        Spacer()
                        Button("Start") { turnOn() }.buttonStyle(.glassProminent).disabled(check.isRunning)
                    }
                }
                .controlSize(.large)
                if let problem, !away.isOn { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
                if let ended = away.ended, !away.isOn {
                    Hint("Last ended \(ended.at.formatted(date: .abbreviated, time: .shortened)) because \(Interface.text(ended.why.text)).")
                }
            } footer: {
                Hint("Your Mac and its screen stay on, so it doesn't lock by itself.",
                     more: "Or say “keep my Mac awake for two hours” or “let my Mac sleep”, also from your phone. “Turn on away mode” is both switches together, so \(AppName.current) can keep working for your phone while you're out.")
            }
            Section {
                Picker("On battery, at", selection: $settings.awayBattery) {
                    ForEach(Self.batteries, id: \.self) { Text("\($0)%").tag($0) }
                }
            } header: { Text("Stops early") } footer: {
                Hint("Also when it gets too hot, or when you quit \(AppName.current).", more: "With the lid closed the heat stays in, so it stops sooner then.")
            }
            Section("Test your Mac with the lid closed") { AwayCheckView(check: check, isOn: away.isOn) }
        }
        .settingsPage("Stay awake")
    }

    private func choose(_ minutes: Int) {
        isCustom = minutes == -1
        if !isCustom { settings.awakeMinutes = minutes } else if settings.awakeMinutes == 0 { settings.awakeMinutes = 90 }
    }

    private struct Parts { var hours, minutes: Int }
    private func part(_ path: WritableKeyPath<Parts, Int>) -> Binding<Int> {
        func parts() -> Parts { Parts(hours: settings.awakeMinutes / 60, minutes: settings.awakeMinutes % 60) }
        return Binding(get: { parts()[keyPath: path] }, set: { new in
            var changed = parts()
            changed[keyPath: path] = max(0, new)
            settings.awakeMinutes = min(StayAwakeRequest.longest, max(1, changed.hours * 60 + changed.minutes))
        })
    }

    private func turnOn() {
        do { try away.start(.chosen); problem = nil } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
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
                Label { Text(Interface.text(line.text)) } icon: {
                    Image(systemName: line.good ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(line.good ? .green : .red)
                        .accessibilityLabel(line.good ? "Good" : "Problem")
                }
            }
            button("Try again")
        case .failed(let why):
            Text(Interface.text(why))
            button("Try again")
        case .ready:
            HStack {
                Hint("Close the lid for 30 seconds, open it and sign in.", more: "MacBooks differ, so test yours once. What happened is shown here. It takes two screenshots and keeps neither.")
                button("Try it")
            }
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
        Toggle("Start \(AppName.current) at login", isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in status = SMAppService.mainApp.status }
        if status == .requiresApproval {
            HStack {
                Hint("Allow it in System Settings › General › Login Items.")
                Button("Open") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
        if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
    }

    private func set(_ on: Bool) {
        do {
            try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            problem = nil
        } catch { problem = tr("macOS didn't change it: \(error.localizedDescription)") }
        status = SMAppService.mainApp.status
    }
}

/// The small sign in the bar: it stays awake for so long, or that ended while nobody was looking.
struct AwaySign: View {
    @ObservedObject var away = Away.shared
    @Binding var seen: Away.Ended?

    var body: some View {
        if away.isOn {
            HStack(spacing: 6) {
                Image(systemName: "cup.and.saucer.fill").foregroundStyle(Brand.coral)
                Text("Awake").lineLimit(1)
                Countdown(away: away).lineLimit(1)
                if away.timeLeft != nil { Button("+30") { away.extend(minutes: 30) }.help("30 minutes more").accessibilityLabel("30 minutes more") }
                Button { away.end() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .help("Let your Mac sleep as usual").accessibilityLabel("Stop staying awake")
            }
            .modifier(AwayChip())
        } else if let ended = away.ended, ended != seen, ended.why.isNews {
            HStack(spacing: 6) {
                Text("Stay awake ended at \(ended.at.formatted(date: .omitted, time: .shortened)) because \(Interface.text(ended.why.text)).\(ended.locked ? tr(" Your Mac was locked then, so \(AppName.current) couldn't use your apps.") : "")")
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
            .frame(maxWidth: BarController.width)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }
}

extension Away.Reason {
    /// Endings the user didn't cause themselves.
    var isNews: Bool { switch self { case .turnedOff, .opened, .closed, .touched, .locked: false; default: true } }
}
