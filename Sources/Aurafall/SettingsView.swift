import AVFoundation
import Combine
import Speech
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            VoiceCheckSettings().tabItem { Label("My voice", systemImage: "person.wave.2") }
            TeachingSettings().tabItem { Label("Teach", systemImage: "graduationcap") }
            AppearanceSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }
            PhoneSettings().tabItem { Label("Phone", systemImage: "iphone") }
            AwaySettings().tabItem { Label("Away", systemImage: "figure.walk") }
            PermissionsView().padding().tabItem { Label("Permissions", systemImage: "lock.shield") }
            UsageView().tabItem { Label("Usage", systemImage: "chart.bar") }
        }
        .frame(width: 520, height: 460)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Picker("Shortcut", selection: $settings.shortcutRaw) {
                ForEach(ShortcutPreset.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .onChange(of: settings.shortcutRaw) { _, _ in Hotkey.shared.register(settings.shortcut) }
            Picker("Model", selection: $settings.speedTierRaw) {
                ForEach(SpeedTier.allCases) { Text("\($0.rawValue) (\($0.model))").tag($0.rawValue) }
            }
            Picker("Action speed", selection: $settings.actionSpeedRaw) {
                ForEach(ActionSpeed.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            LabeledContent("Mouse speed") {
                HStack { Image(systemName: "tortoise"); Slider(value: $settings.mouseSpeed, in: 0...1); Image(systemName: "hare") }
            }
            LabeledContent("Review pause") {
                Stepper("\(Int(settings.confirmSeconds)) s before sending or deleting", value: $settings.confirmSeconds, in: 2...15)
            }
            Toggle("Send voice requests automatically when I pause", isOn: $settings.voiceAutoSend)
            LoginItem()
            Section("Wake by name") {
                Toggle("Listen for its name", isOn: $settings.wakeByName)
                TextField("Name", text: $settings.wakeName, prompt: Text(WakeName.standard)).disabled(!settings.wakeByName)
                Text("Say “Hi \(settings.wakeName.isEmpty ? WakeName.standard : settings.wakeName)” to open the bar and talk, and “bye” to put it away. The microphone stays on, so macOS shows its orange dot. Until it hears the name, nothing leaves this Mac or is kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onChange(of: settings.wakeByName) { Voice.shared.updateStandby() }
            SpeechSettings()
            Section("Custom instructions") {
                TextEditor(text: $settings.customInstructions)
                    .font(.system(size: 12))
                    .frame(height: 80)
                Text("Remembered across sessions, e.g. “Use Google Docs instead of Word.” Applies to the next session.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Memory") {
                Text(settings.memory.isEmpty ? "Nothing remembered yet." : settings.memory)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if Routine.count > 0 {
                    Text("Requests it can repeat instantly: \(Routine.count)").font(.caption).foregroundStyle(.secondary)
                }
                Button("Reset \(AppName.current)'s memory", role: .destructive) { settings.memory = ""; Routine.forgetAll() }
                    .disabled(settings.memory.isEmpty && Routine.count == 0)
                Button("Forget recent conversation") { Agent.clearHistory(); Agent.shared.interrupt(); Agent.shared.prewarm() }
            }
            Section("Claude Code") {
                TextField("claude CLI path", text: $settings.claudePath, prompt: Text(ClaudeLocator.find() ?? "/path/to/claude"))
                Text("\(AppName.current) runs your local Claude Code and uses your Claude account's usage.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if AppName.isRenamed { Text("Based on Aurafall by Eunchan (Daniel) Hwang, MIT License").font(.caption).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
    }
}

struct SpeechSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var natural = NaturalVoice.shared
    @State private var voices = Speaker.voices()

    var body: some View {
        Section("Spoken replies") {
            Toggle("Read replies aloud", isOn: $settings.speakReplies)
            Picker("Voice", selection: $settings.voiceID) {
                ForEach(NaturalVoice.voices, id: \.id) { Text("\($0.name) (natural)").tag($0.id == NaturalVoice.voices[0].id ? "" : $0.id) }
                Divider()
                ForEach(voices, id: \.identifier) { Text(Speaker.label($0)).tag($0.identifier) }
            }
            .disabled(!settings.speakReplies)
            Button("Hear a sample") { Speaker.shared.say("I replied to Sam and moved the meeting to three thirty.", here: true) }
                .disabled(!settings.speakReplies)
            if natural.state == .loading {
                Text("Getting the natural voice ready. The first time downloads about 150 MB; until then replies use the Mac's voice.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if natural.state == .failed {
                HStack {
                    Text("Couldn't get the natural voice, so replies use the Mac's voice.").font(.caption).foregroundStyle(.secondary)
                    Button("Try again") { Speaker.shared.warmUp() }
                }
            }
        }
        .onChange(of: settings.speakReplies) { Speaker.shared.warmUp() }
        .onChange(of: settings.voiceID) { Speaker.shared.warmUp() }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in voices = Speaker.voices() }
    }
}

struct AppearanceSettings: View {
    @EnvironmentObject var settings: AppSettings
    private static let swatches = ["", "black", "white", "yellow", "blue", "indigo", "pink", "green"]

    var body: some View {
        Form {
            row("Reply background", $settings.replyBackgroundHex)
            row("Reply text", $settings.replyTextHex)
            Section("Preview") {
                ReplyCard(text: "Click the blue Share button in the top right.").padding(.vertical, 8)
            }
            Text("You can also just ask: “make your text yellow on black.”").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func row(_ title: String, _ value: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                ForEach(Self.swatches, id: \.self) { s in
                    Button { value.wrappedValue = s } label: {
                        Circle()
                            .fill(s.isEmpty ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(hex: s) ?? .clear))
                            .overlay(Circle().strokeBorder(value.wrappedValue == s ? Color.accentColor : .gray.opacity(0.4), lineWidth: value.wrappedValue == s ? 2 : 1))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(s.isEmpty ? "Glass (default)" : s)
                }
            }
        }
    }
}

struct UsageView: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        Form {
            Section("This week") {
                LabeledContent("Active time", value: Duration.seconds(settings.usageWeekSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                LabeledContent("Tokens", value: settings.usageWeekTokens.formatted())
                LabeledContent("Equivalent API cost", value: settings.usageWeekCost.formatted(.currency(code: "USD")))
            }
            Text("Usage counts against your Claude plan's limits, shared with Claude Code. Check remaining limits with /usage in Claude Code.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

/// Permission checklist used by onboarding and Settings.
struct PermissionsView: View {
    @State private var tick = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Screen Recording", "So \(AppName.current) can see your screen.", Permissions.screen,
                request: { PermissionGuide.shared.start(.screen) }, pane: nil)
            row(Permissions.perAppControl ? "System & App Protection Override" : "Accessibility",
                Permissions.someAppsOnly ? "On for some apps only, so \(AppName.current) can't use the rest." : "So \(AppName.current) can click and type for you.",
                Permissions.accessibility,
                request: { PermissionGuide.shared.start(.accessibility) }, pane: nil)
            row("Microphone & Speech (optional)", "Only needed for voice.", Permissions.voice,
                request: { Task { _ = await Voice.requestAuthorization() } }, pane: "Privacy_Microphone")
            row("Claude Code", "Your local `claude` CLI, signed in.", ClaudeLocator.find() != nil,
                request: nil, pane: nil)
        }
        .id(tick)
        .onReceive(timer) { _ in tick += 1 }
    }

    private func row(_ title: String, _ detail: String, _ granted: Bool, request: (() -> Void)?, pane: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2).foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted, let request {
                Button("Grant") {
                    request()
                    if let pane, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.glass)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

enum Permissions {
    static var screen: Bool { CGPreflightScreenCaptureAccess() }
    /// Full control. On macOS 27.3+ plain AXIsProcessTrusted() is also true when only a few apps are allowed.
    static var accessibility: Bool {
        guard let bundleKey, let allApps else { return AXIsProcessTrusted() }
        return AXIsProcessTrustedWithOptions([bundleKey: allApps, kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary)
    }
    static var someAppsOnly: Bool { perAppControl && !accessibility && AXIsProcessTrusted() }
    /// macOS 27.3 replaced the Accessibility switch with "System & App Protection Override".
    static var perAppControl: Bool { bundleKey != nil && allApps != nil }

    // Looked up at run time so this still builds with SDKs older than 27.3.
    private static let bundleKey = axConstant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApps = axConstant("kAXTrustedCheckTargetAllApplications")
    private static func axConstant(_ name: String) -> String? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)?.assumingMemoryBound(to: CFString?.self).pointee as String?   // -2: RTLD_DEFAULT
    }
    static var voice: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && SFSpeechRecognizer.authorizationStatus() == .authorized
    }
}

struct OnboardingView: View {
    @EnvironmentObject var settings: AppSettings
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            LogoMark(size: 72, animating: true)
            Text("Welcome to \(AppName.current)").font(.largeTitle.bold())
            Text("Ask in words or voice and \(AppName.current) uses your Mac for you: it sees the screen, clicks, types, and shows you where things are.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420)
            PermissionsView()
            Text("Press \(settings.shortcut.rawValue) anywhere to summon the bar. Press it again, hit Esc twice, or say “stop” to stop. Move your mouse to take over at any time.")
                .font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440)
            Button("Get started") { settings.onboarded = true; onDone() }
                .buttonStyle(.glassProminent).controlSize(.large)
        }
        .padding(32)
        .frame(width: 560)
    }
}
