import AVFoundation
import Combine
import Speech
import SwiftUI

/// Keep titles, search terms and destinations together so both languages use the same navigation.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, notifications, speech, memory, teach, tasks
    case phone, voice, confirmations, permissions, awake, usage, backup

    var id: Self { self }

    var item: (title: String, icon: String, color: Color, terms: String) {
        switch self {
        case .general: ("General", "gearshape.fill", .gray, "shortcut keyboard hotkey action pause cursor login startup language AI service model API key Claude Code live view mouse action speed control screen frame 快捷键 登录 语言 模型 密钥 鼠标 速度 操作 实时画面")
        case .appearance: ("Appearance", "paintpalette.fill", .indigo, "replies color colour light dark glass contrast styles swatches 浅色 深色 对比度 background text preview default colors 配色 默认 颜色 背景 文字 预览")
        case .notifications: ("Notifications", "bell.fill", .red, "alerts chat quiet hours schedule sound silence reset 通知 聊天 安静时段 提醒")
        case .speech: ("Speech", "waveform", .orange, "voice wake listening microphone name Jarvis send sound replies read aloud Mandarin Chinese speed 声音 语音 唤醒 名字 麦克风 中文 朗读 语速")
        case .memory: ("Memory", "brain", .pink, "history conversation custom instructions routines forget reset 记忆 对话 自定义指令 流程 忘记 重置")
        case .teach: ("Teach", "graduationcap.fill", .blue, "practice rules learn training 教学 规则 练习")
        case .tasks: ("Tasks", "calendar", .red, "schedule shortcut reminder automation 定时 快捷任务 提醒")
        case .phone: ("Phone", "iphone", .green, "iPhone Android remote pair connect Tailscale Face ID FaceID unlock 手机 远程 配对 连接 面容 解锁")
        case .voice: ("My voice", "person.wave.2.fill", .purple, "only me owner record learning train recognition unlock password 识别 录音 学习 解锁 密码")
        case .confirmations: ("Confirmations", "checkmark.shield.fill", .blue, "ask approval safety countdown away 确认 批准 安全 倒计时")
        case .permissions: ("Permissions", "hand.raised.fill", .blue, "privacy accessibility microphone screen recording access grant 隐私 辅助功能 麦克风 录屏 屏幕录制 授权")
        case .awake: ("Stay awake", "cup.and.saucer.fill", .orange, "sleep lid away battery display 睡眠 合盖 离开 电池")
        case .usage: ("Usage", "chart.bar.fill", .teal, "cost tokens timing log performance statistics 费用 时间 日志 性能 统计")
        case .backup: ("Backup", "externaldrive.fill", .gray, "import export restore settings 导入 导出 恢复 设置")
        }
    }

    func matches(_ query: String, language: Language) -> Bool {
        let index = [item.title, Interface.translate(item.title, language), item.terms].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { index.localizedStandardContains(String($0)) }
    }

    @MainActor @ViewBuilder var page: some View {
        switch self {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .notifications: Form {
            SettingsNote(.notifications, "Choose which chats to check and when alerts should wait.")
            ChatScanSettings()
            QuietHoursSettings()
        }.settingsPage("Notifications")
        case .speech: SpeechPreferences()
        case .memory: MemoryPreferences()
        case .teach: TeachingSettings()
        case .tasks: TaskSettings()
        case .phone: PhoneSettings()
        case .voice: VoiceCheckSettings()
        case .confirmations: ConfirmSettings()
        case .permissions: ScrollView { PermissionsView().padding(20) }.settingsPage("Permissions")
        case .awake: StayAwakeSettings()
        case .usage: UsageView()
        case .backup: Form {
            SettingsNote(.backup, "Move preferences to another Mac. Pair phones and grant permissions again on that Mac.")
            BackupSettings()
        }.settingsPage("Backup")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var selection: SettingsPane? = .general
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var results: [SettingsPane] {
        SettingsPane.allCases.filter { $0.matches(query, language: settings.ownLanguage) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if query.isEmpty {
                    rows([.general, .appearance, .notifications])
                    Section("Assistant") { rows([.speech, .memory, .teach, .tasks]) }
                    Section("Access") { rows([.phone, .voice, .confirmations, .permissions]) }
                    Section("System") { rows([.awake, .usage, .backup]) }
                } else {
                    rows(results)
                }
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, 27)
            .overlay { if !query.isEmpty && results.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, placement: .sidebar, prompt: Text("Search settings"))
            .searchFocused($searchFocused)
            .background {
                Button("Search settings") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .hidden()
            }
            .onChange(of: query) { _, text in
                guard !text.isEmpty, let first = results.first else { return }
                if !results.contains(selection ?? .general) { selection = first }
            }
            .onSubmit(of: .search) { if let first = results.first { selection = first } }
            .navigationSplitViewColumnWidth(min: 190, ideal: 218, max: 280)
        } detail: {
            (selection ?? .general).page
                .frame(maxWidth: 760, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 754, idealWidth: 880, minHeight: 520, idealHeight: 674)
        .inOwnLanguage()
    }

    private func rows(_ pages: [SettingsPane]) -> some View {
        ForEach(pages) { page in
            let item = page.item
            Label {
                Text(Interface.text(item.title)).lineLimit(1)
            } icon: {
                Image(systemName: item.icon)
                    .resizable().scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: 14, height: 14)
                    .foregroundStyle(.white)
                    .frame(width: 21, height: 21)
                    .background(item.color.gradient, in: .rect(cornerRadius: 6))
                    .accessibilityHidden(true)
            }
            .tag(page)
        }
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                ShortcutPreview(shortcut: settings.shortcut)
                Picker("Shortcut", selection: $settings.shortcutRaw) {
                    ForEach(ShortcutPreset.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .onChange(of: settings.shortcutRaw) { _, _ in Hotkey.shared.register(settings.shortcut) }
                if settings.shortcut.isTaken {
                    Text("macOS uses \(settings.shortcut.rawValue) as well, so it may not open \(AppName.current).\(ShortcutPreset.free.map { tr(" \($0.rawValue) is free.") } ?? "")").font(.caption).foregroundStyle(.secondary)
                }
                LoginItem()
            }
            InterfaceSettings()
            Section("Control") {
                Picker("Action speed", selection: $settings.actionSpeedRaw) {
                    ForEach(ActionSpeed.allCases) { Text(Interface.text($0.rawValue)).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Mouse speed") {
                    HStack { Image(systemName: "tortoise"); Slider(value: $settings.mouseSpeed, in: 0...1); Image(systemName: "hare") }
                }
                ControlPreview(speed: settings.actionSpeed, glide: settings.mouseMoveDuration)
                Toggle(isOn: $settings.liveFrames) {
                    Text("Keep a recent screen frame during tasks")
                    Text("Reuses a recent frame so the next screen check can start sooner.")
                }
                    .onChange(of: settings.liveFrames) { _, on in if !on { ScreenCapture.shared.stopStream() } }
            }
            Section("AI") {
                if settings.mustChooseAI { Button("Choose your AI…") { AIChoice.shared.show() } } else { ServiceSettings() }
                if settings.provider == .claude, !settings.mustChooseAI {
                    Picker("Model", selection: $settings.speedTierRaw) {
                        ForEach(SpeedTier.allCases) { Text("\(Interface.text($0.rawValue)) (\($0.model))").tag($0.rawValue) }
                    }
                }
            }
            LiveGuideSettings()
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

private struct SpeechPreferences: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            SpeechPreview()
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
                Hint("When name listening is on, the microphone stays active.",
                     more: "The microphone stays on, so macOS shows its orange dot. Until it hears the name, nothing leaves this Mac or is kept. To be heard from further away, turn up Input volume in System Settings › Sound › Input.")
            }
            ChineseSettings()
            SpeechSettings()
        }
        .settingsPage("Speech")
    }
}

private struct MemoryPreferences: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var routines = SavedRoutines.shared
    @State private var asksToReset = false

    var body: some View {
        Form {
            SettingsNote(.memory, "Instructions guide future replies. Saved routines repeat the steps of a task you already taught.")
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
        }
        .settingsPage("Memory")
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
            Section {
                ReplyPreviewDesktop()
            } header: { Text("Preview") } footer: {
                Hint("Try a color below to see how replies will look above the bar.")
            }
            Section("Reply style") {
                ReplyStyles()
            }
            Section("Replies") {
                row("Background", $settings.replyBackgroundHex)
                row("Text", $settings.replyTextHex)
                if !settings.replyBackgroundHex.isEmpty, settings.replyBackground == settings.replyText {
                    Label("Choose different colors so the text is easier to read.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                Button("Restore default colors") {
                    settings.replyBackgroundHex = ""
                    settings.replyTextHex = ""
                }
                .disabled(settings.replyTextHex.isEmpty && settings.replyBackgroundHex.isEmpty)
            }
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
                    .help(s.isEmpty ? (title == "Text" ? tr("Default") : tr("Glass (default)")) : Interface.text(s))
                    .accessibilityLabel(s.isEmpty ? tr("Default") : Interface.text(s))
                    .accessibilityAddTraits(value.wrappedValue == s ? .isSelected : [])
                }
            }
        }
    }
}

struct UsageView: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        Form {
            SettingsNote(.usage, "The cost estimate shows what the same Claude usage would cost at API rates. Check your provider for your bill.")
            Section {
                LabeledContent("Active time", value: Duration.seconds(settings.usageWeekSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                LabeledContent("Tokens", value: settings.usageWeekTokens.formatted())
                LabeledContent("Equivalent API cost", value: settings.usageWeekCost.formatted(.currency(code: "USD")))
            } header: { Text("This week") } footer: {
                if settings.provider == .claude { Hint("Counts toward your Claude plan. Type /usage in Claude Code to see what's left.") } else {
                    Hint("Claude only. What \(settings.provider == .other ? tr("your AI service") : settings.provider.rawValue) charges is on its website.")
                }
            }
            TimingSettings()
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
