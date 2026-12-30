import AVFoundation
import Combine
import Speech
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Confirmations", systemImage: "checkmark.shield") { ConfirmSettings() }
            Tab("My voice", systemImage: "person.wave.2") { VoiceCheckSettings() }
            Tab("Teach", systemImage: "graduationcap") { TeachingSettings() }
            Tab("Appearance", systemImage: "paintpalette") { AppearanceSettings() }
            Tab("Phone", systemImage: "iphone") { PhoneSettings() }
            Tab("Stay awake", systemImage: "cup.and.saucer") { StayAwakeSettings() }
            Tab("Tasks", systemImage: "clock.badge.checkmark") { TaskSettings() }
            Group {   // a view takes ten at most
                Tab("Permissions", systemImage: "lock.shield") { ScrollView { PermissionsView().padding(20) }.settingsPage("Permissions") }
                Tab("Usage", systemImage: "chart.bar") { UsageView() }
                Tab("Backup", systemImage: "externaldrive") { Form { BackupSettings() }.settingsPage("Backup") }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .frame(width: 680, height: 480)
        .inOwnLanguage()
        .containerBackground(.thinMaterial, for: .window)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var routines = SavedRoutines.shared
    @State private var asksToReset = false

    var body: some View {
        Form {
            InterfaceSettings()
            Section {
                Picker("Shortcut", selection: $settings.shortcutRaw) {
                    ForEach(ShortcutPreset.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .onChange(of: settings.shortcutRaw) { _, _ in Hotkey.shared.register(settings.shortcut) }
                if settings.shortcut.isTaken {
                    Text("macOS uses \(settings.shortcut.rawValue) as well, so it may not open \(AppName.current).\(ShortcutPreset.free.map { tr(" \($0.rawValue) is free.") } ?? "")").font(.caption).foregroundStyle(.secondary)
                }
                LoginItem()
            }
            Section("AI") {
                if settings.mustChooseAI { Button("Choose your AI…") { AIChoice.shared.show() } } else { ServiceSettings() }
                if settings.provider == .claude, !settings.mustChooseAI {
                    Picker("Model", selection: $settings.speedTierRaw) {
                        ForEach(SpeedTier.allCases) { Text("\(Interface.text($0.rawValue)) (\($0.model))").tag($0.rawValue) }
                    }
                }
            }
            Section("Control") {
                Picker("Action speed", selection: $settings.actionSpeedRaw) {
                    ForEach(ActionSpeed.allCases) { Text(Interface.text($0.rawValue)).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Mouse speed") {
                    HStack { Image(systemName: "tortoise"); Slider(value: $settings.mouseSpeed, in: 0...1); Image(systemName: "hare") }
                }
                Toggle("Keep a recent screen frame during tasks", isOn: $settings.liveFrames)
                    .onChange(of: settings.liveFrames) { _, on in if !on { ScreenCapture.shared.stopStream() } }
            }
            Section {
                Toggle("Send when I stop talking", isOn: $settings.voiceAutoSend)
                Toggle("Listening sounds", isOn: $settings.listeningSounds)
                Toggle("Listen for its name", isOn: $settings.wakeByName)
                    .onChange(of: settings.wakeByName) { Voice.shared.updateStandby() }
                if settings.wakeByName {
                    TextField("Name", text: $settings.wakeName, prompt: Text(WakeName.standard))
                    Toggle("Say hi and bye back", isOn: $settings.greetsBack).disabled(!settings.speakReplies)
                }
            } header: { Text("Voice") } footer: {
                Hint("“Hi \(settings.wakeName.isEmpty ? WakeName.standard : settings.wakeName)” opens the bar, “bye” closes it.",
                     more: "The microphone stays on, so macOS shows its orange dot. Until it hears the name, nothing leaves this Mac or is kept. To be heard from further away, turn up Input volume in System Settings › Sound › Input.")
            }
            ChineseSettings()
            SpeechSettings()
            LiveGuideSettings()
            ChatScanSettings()
            QuietHoursSettings()
            Section {
                TextEditor(text: $settings.customInstructions).font(.system(size: 12)).scrollContentBackground(.hidden).frame(height: 64).accessibilityLabel("Custom instructions")
            } header: { Text("Custom instructions") } footer: { Hint("Like “Use Google Docs instead of Word.” Counts from the next session on.") }
            Section("Memory") {
                if settings.memory.isEmpty { Text("Nothing remembered yet.").foregroundStyle(.secondary) } else {
                    DisclosureGroup("What it remembers") { Text(settings.memory).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                HStack {
                    Button("Forget recent conversation") { Agent.clearHistory(); Agent.shared.interrupt(); Agent.shared.prewarm() }
                    Spacer()
                    Button("Reset memory", role: .destructive) { asksToReset = true }
                        .disabled(settings.memory.isEmpty && routines.all.isEmpty)
                        .confirmationDialog("Reset memory?", isPresented: $asksToReset) {
                            Button("Delete notes and routines", role: .destructive) { settings.memory = ""; routines.forgetAll(); Agent.shared.restartWhenIdle() }
                        } message: { Text(RoutineSettings.resetText(routines.all.count)) }
                }
            }
            RoutineSettings()
            TimingSettings()
            Section {
                TextField("Path", text: $settings.claudePath, prompt: Text(ClaudeLocator.find() ?? "/path/to/claude"))
            } header: { Text("Claude Code") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Hint("The program that runs every AI you can choose. Only Claude itself needs a Claude account.")
                    if AppName.isRenamed { Hint("Based on Aurafall by Eunchan (Daniel) Hwang, MIT License") }
                }
            }
        }
        .settingsPage("General")
    }
}

/// Which AI answers, and the key for it if it isn't Claude.
struct ServiceSettings: View {
    @EnvironmentObject var settings: AppSettings
    var hasPicker = true   // the window after the setup has its own
    @State private var key = ""
    @State private var hasKey = false
    @State private var canMoveKey = false
    @State private var problem: String?

    var body: some View {
        if hasPicker {
            Picker("Service", selection: $settings.providerRaw) {
                ForEach(Provider.allCases) { Text(Interface.text($0.rawValue)).tag($0.rawValue) }
            }
            .onChange(of: settings.providerRaw) { refresh(); Agent.shared.restartWhenIdle() }
            .onAppear(perform: refresh)
        }
        if settings.provider == .other {
            TextField("Address", text: $settings.serviceAddress, prompt: Text(verbatim: "http://localhost:11434"))
                .onChange(of: settings.serviceAddress) { refresh() }
            TextField("Model", text: $settings.serviceModel, prompt: Text(verbatim: "qwen3.5"))
                .onChange(of: settings.serviceModel) { checkKeys() }
        }
        if settings.provider == .openRouter {
            Picker("Model", selection: $settings.openRouterModel) {
                ForEach(Provider.openRouterModels, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
            }
            .onChange(of: settings.openRouterModel) { Agent.shared.restartWhenIdle() }
        }
        if settings.provider != .claude {
            HStack {
                SecureField("API key", text: $key, prompt: Text(hasKey ? "Saved" : settings.service?.isLocal == true ? "Not needed" : "Paste it here")).onSubmit(save)
                Button(key.isEmpty && hasKey ? "Remove" : "Save", action: save).disabled(!canSave)
            }
            .onAppear(perform: checkKeys)
            if canMoveKey, key.isEmpty, let service = settings.service, let legacy = service.legacyKey {
                Hint("An older key was saved for \(legacy.account). Move it only if it belongs to \(service.url.absoluteString).")
                Button("Move saved key to this address") {
                    do {
                        try legacy.move(to: service.keyAccount)
                        keyChanged()
                    } catch { showKeyError(error) }
                }
            }
            if let page = settings.provider.preset.flatMap({ URL(string: $0.keyPage) }) { Link("Get a key", destination: page).font(.caption) }
            if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) } else { note }
        }
    }

    private var note: Hint {
        guard let service = settings.service else { return Hint("Needs a model that sees pictures.", more: "The address has to be an Anthropic-compatible HTTPS base URL without credentials, query or fragment. HTTP works on this Mac.") }
        if service.isLocal { return Hint("Pictures of your screen go to \(service.model) on this Mac.") }
        let passesOn = settings.provider == .openRouter ? tr(" passes them on to the maker of the model and") : ""
        return Hint("Your requests and pictures of your screen go to \(service.url.host() ?? ""), which\(passesOn) bills you.", more: "Claude doesn't bill you for these. The key is kept in your Keychain.")
    }

    private func checkKeys() {
        hasKey = settings.service?.hasKey ?? false
        canMoveKey = !hasKey && settings.service?.legacyKey?.exists == true
    }

    private func refresh() { (key, problem) = ("", nil); checkKeys() }

    private func keyChanged() {
        refresh()
        Agent.shared.interrupt()
        Agent.shared.prewarm()
    }

    private func showKeyError(_ error: Error) {
        problem = tr("Couldn't save the key: \((error as? ToolError)?.message ?? error.localizedDescription)")
    }

    private var canSave: Bool {
        guard settings.service != nil else { return false }
        return key.isEmpty ? hasKey : !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard canSave, let service = settings.service else { return }
        do {
            try service.save(key: key)
            keyChanged()
        } catch { showKeyError(error) }
    }
}

struct ChatScanSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Tell me when AI chats finish or need input", isOn: $settings.watchChats)
                .onChange(of: settings.watchChats) { ChatScan.shared.applySetting() }
            if settings.watchChats {
                ForEach(ChatApp.allCases) { app in
                    Toggle(Interface.text(app.name), isOn: Binding { settings.watchedChatApps.contains(app) } set: { on in
                        if on { settings.watchedChatApps.insert(app) } else { settings.watchedChatApps.remove(app) }
                        ChatScan.shared.applySetting()
                    })
                }
            }
            Toggle("Tell me when my ChatGPT or Claude usage has reset", isOn: $settings.usageAlerts)
                .onChange(of: settings.usageAlerts) { UsageAlerts.shared.applySetting() }
        } header: { Text("Chat alerts") } footer: {
            Hint("Also for chats you started yourself, not only those \(AppName.current) sent.",
                 more: "It checks supported apps without switching windows, with a five-second pause between scans. It can tell you when an agent asks a question or needs approval, including in the chat you have open. Completion alerts are quiet for the chat you are looking at. If you are away, your phone tells you.\n\nJarvis checks titles, status, and where available the end of a recent reply on this Mac. It sends only the short alert to your phone. In ChatGPT it can follow the open chat and longer work.")
        }
    }
}

struct SpeechSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var natural = NaturalVoice.shared
    @State private var voices = Speaker.voices()
    @State private var mandarin = ChineseVoice.voices()

    var body: some View {
        Section("Spoken replies") {
            Toggle("Read replies aloud", isOn: $settings.speakReplies)
            Picker("Voice", selection: $settings.voiceID) {
                ForEach(NaturalVoice.voices, id: \.id) { Text("\($0.name) (natural)").tag($0.id == NaturalVoice.voices[0].id ? "" : $0.id) }
                Divider()
                ForEach(voices, id: \.identifier) { Text(Speaker.label($0)).tag($0.identifier) }
            }
            .disabled(!settings.speakReplies)
            Picker("Mandarin voice", selection: $settings.mandarinVoiceID) {
                ForEach(NaturalVoice.mandarinVoices, id: \.id) { Text("\(Interface.text($0.name)) (natural)").tag($0.id == NaturalVoice.mandarinVoices[0].id ? "" : $0.id) }
                Divider()
                ForEach(mandarin, id: \.identifier) { Text(ChineseVoice.label($0)).tag($0.identifier) }
            }
            .disabled(!settings.speakReplies)
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $settings.speechSpeed, in: Tempo.range, step: 0.1) { Text("Speed") }.labelsHidden()
                    Text(Tempo.label(settings.speechSpeed)).monospacedDigit().foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                }
            }
            .disabled(!settings.speakReplies)
            HStack {
                Button("Play a sample") { Speaker.shared.say("I replied to Sam and moved the meeting to three thirty.", here: true) }
                if !mandarin.isEmpty { Button("In Mandarin") { Speaker.shared.say(ChineseVoice.sample, here: true) }.accessibilityLabel("Play a sample in Mandarin") }
            }
            .disabled(!settings.speakReplies)
            if !settings.understandChinese, NaturalVoice.mandarinID(chosen: settings.mandarinVoiceID) != nil { Hint("The natural Mandarin voice comes with “Understand Chinese”. Until then it's the Mac's voice.") }
            if natural.state == .loading {
                Hint("Getting the natural voice (150 MB, once). Until then it's the Mac's voice.")
            } else if natural.state == .failed {
                HStack {
                    Hint("Couldn't get the natural voice, so it's the Mac's voice.")
                    Button("Try again") { Speaker.shared.warmUp() }
                }
            }
        }
        .onChange(of: settings.speakReplies) { Speaker.shared.warmUp() }
        .onChange(of: settings.voiceID) { Speaker.shared.warmUp() }
        .onChange(of: settings.mandarinVoiceID) { Speaker.shared.warmUp() }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in (voices, mandarin) = (Speaker.voices(), ChineseVoice.voices()) }
    }
}

struct AppearanceSettings: View {
    @EnvironmentObject var settings: AppSettings
    private static let swatches = ["", "black", "white", "yellow", "blue", "indigo", "pink", "green"]

    var body: some View {
        Form {
            Section("Replies") {
                row("Background", $settings.replyBackgroundHex)
                row("Text", $settings.replyTextHex)
            }
            Section {
                ReplyCard(text: "Click the blue Share button in the top right.").padding(.vertical, 8)
            } header: { Text("Preview") } footer: { Hint("Or just ask: “make your text yellow on black.”") }
        }
        .settingsPage("Appearance")
    }

    private func row(_ title: String, _ value: Binding<String>) -> some View {
        LabeledContent(Interface.text(title)) {
            HStack(spacing: 6) {
                ForEach(Self.swatches, id: \.self) { s in
                    Button { value.wrappedValue = s } label: {
                        Circle()
                            .fill(s.isEmpty ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(hex: s) ?? .clear))
                            .overlay(Circle().strokeBorder(value.wrappedValue == s ? Color.accentColor : .gray.opacity(0.4), lineWidth: value.wrappedValue == s ? 2 : 1))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(s.isEmpty ? tr("Glass (default)") : Interface.text(s))
                }
            }
        }
    }
}

struct UsageView: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        Form {
            Section {
                LabeledContent("Active time", value: Duration.seconds(settings.usageWeekSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                LabeledContent("Tokens", value: settings.usageWeekTokens.formatted())
                LabeledContent("Equivalent API cost", value: settings.usageWeekCost.formatted(.currency(code: "USD")))
            } header: { Text("This week") } footer: {
                if settings.provider == .claude { Hint("Counts toward your Claude plan. Type /usage in Claude Code to see what's left.") } else {
                    Hint("Claude only. What \(settings.provider == .other ? tr("your AI service") : settings.provider.rawValue) charges is on its website.")
                }
            }
        }
        .settingsPage("Usage")
    }
}

/// Permission checklist used by onboarding and Settings.
struct PermissionsView: View {
    @State private var tick = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Screen Recording", "To see your screen.", Permissions.screen,
                request: { PermissionGuide.shared.start(.screen) }, pane: nil)
            row(Permissions.perAppControl ? "System & App Protection Override" : "Accessibility",
                Permissions.someAppsOnly ? "On for some apps only. It can't use the rest." : "To click and type for you.",
                Permissions.accessibility,
                request: { PermissionGuide.shared.start(.accessibility) }, pane: nil)
            row("Microphone & Speech (optional)", "To talk to it.", Permissions.voice,
                request: { Task { _ = await Voice.requestAuthorization() } }, pane: "Privacy_Microphone")
        }
        .id(tick)
        .onReceive(timer) { _ in tick += 1 }
    }

    private func row(_ title: String, _ detail: String, _ granted: Bool, request: (() -> Void)?, pane: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2).foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(Interface.text(title)).font(.headline)
                Text(Interface.text(detail)).font(.caption).foregroundStyle(.secondary)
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
            ChineseQuestion()
            Text("Press \(settings.shortcut.rawValue) anywhere to summon the bar. Press it again, hit Esc twice, or say “stop” to stop. Move your mouse to take over at any time.")
                .font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440)
            Button("Continue") {
                settings.onboarded = true
                onDone()
            }
                .buttonStyle(.glassProminent).controlSize(.large)
        }
        .padding(32)
        .frame(width: 560)
    }
}
