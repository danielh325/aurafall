import SwiftUI

/// The conversation, with everything to talk below it.
struct TalkScreen: View {
    @Environment(Phone.self) private var phone
    @State private var isWatching = false
    @State private var showsHelp = false
    @Environment(\.openURL) private var openURL
    @State private var showsControls = false
    @State private var asksToRemove = false
    @AppStorage("scrollDistance") private var scrollDistance = LiveSize.medium
    @AppStorage("captionSize") private var captionSize = LiveSize.medium
    @Namespace private var screen

    var body: some View {
        @Bindable var phone = phone
        let ui = phone.ui
        NavigationStack {
            ScrollView { Conversation().frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity).scenePadding() }
                .defaultScrollAnchor(.top)
                .scrollDismissesKeyboard(.interactively)   // needs the usual bounce: with .basedOnSize a short conversation doesn't move, and the keyboard stays
                .overlay { if ui.isEmpty && phone.alerts.isEmpty { Welcome() } }
                .safeAreaBar(edge: .bottom) { TalkBar(screen: screen) { isWatching = true } }
                .background { Glow() }
                .navigationTitle(ui.macName ?? "")
                .navigationSubtitle(ui.isConnected ? "Connected" : "Not Connected")
                .toolbarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .fullScreenCover(isPresented: $isWatching) { WatchScreen().navigationTransition(.zoom(sourceID: "screen", in: screen)) }
        .fullScreenCover(isPresented: Binding(get: { phone.practicingWake }, set: { if !$0 { phone.endWakePractice() } })) { WakePractice() }
        .sheet(isPresented: $showsHelp) { HelpScreen() }
        .sheet(isPresented: $showsControls) { if let controls = phone.controls { ControlsScreen(controls: controls) } }
        .fullScreenCover(item: Binding(get: { phone.training }, set: { if $0 == nil { phone.endTraining() } })) { VoiceScreen(training: $0) }
        .sensoryFeedback(.success, trigger: phone.acceptedCount)
        .alert("Hands-Free", isPresented: $phone.asksToListen) {
            Button("Cancel", role: .cancel) {}
            Button("Start Listening") { phone.startHandsFree() }
        } message: {
            Text("The microphone stays on in other apps and while locked. Anyone can say “Hey Jarvis” to send speech to your Mac. “Bye Jarvis” returns to standby. Hold the Dynamic Island and tap Mic Off to turn off the mic. Listening resumes after calls if iOS allows.")
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: ui.isHearing) { $1 }   // now the first word isn't lost
        .sensoryFeedback(.warning, trigger: ui.state?.confirm?.id) { $1 != nil }
        .onChange(of: ui.status) { if !ui.isListening && !ui.isSpeaking { AccessibilityNotification.Announcement(ui.status).post() } }
        .onChange(of: ui.notice) { if let text = ui.notice?.text, !ui.isSpeaking { AccessibilityNotification.Announcement(text).post() } }
    }

    private var sizes: some View { ForEach(LiveSize.allCases, id: \.self) { Text($0.name) } }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var phone = phone
        if phone.requestLanguage != .auto && (phone.language == .zh || Locale.preferredLanguages.contains(where: { $0.hasPrefix("zh") })) {
            ToolbarItem(placement: .topBarLeading) {
                Button(phone.language == .zh ? "中" as String : "EN") { phone.automatic = false; phone.language = phone.language == .zh ? .en : .zh }
                    .accessibilityLabel("Spoken Language")
                    .accessibilityValue(phone.language == .zh ? "Chinese" : "English")
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            Button(phone.pausedForCall ? "Cancel Automatic Resume" : phone.ui.handsFree ? "Turn Off Hands-Free" : "Hands-Free", systemImage: phone.pausedForCall ? "mic.slash.fill" : phone.ui.handsFree ? "waveform.circle.fill" : "waveform") {
                if phone.ui.handsFree || phone.pausedForCall { phone.endHandsFree() } else { phone.asksToListen = true }
            }
            .disabled(!phone.pausedForCall && !phone.ui.handsFree && phone.ui.isBusy)
        }
        ToolbarItem(placement: .topBarTrailing) { FaceUnlockButton() }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                Button("Settings", systemImage: "gearshape") { showsControls = true }
                    .accessibilityIdentifier("jarvis.settings")
                Picker("Spoken Language", systemImage: "character.bubble", selection: Binding(get: { phone.requestLanguage }, set: { choice in
                    phone.automatic = choice == .auto
                    if choice != .auto { phone.language = choice }
                })) {
                    if phone.ui.state?.auto == true { Text("Automatic").tag(Lang.auto) }
                    Text("English").tag(Lang.en)
                    Text("Chinese").tag(Lang.zh)
                }
                .pickerStyle(.menu)
                Button("Enable Completion Alerts", systemImage: "bell") { phone.enableNotifications() }
                Button("Teach This iPhone “Hey Jarvis”", systemImage: "waveform.badge.mic") { phone.beginWakePractice() }.disabled(!phone.canTrain || phone.ui.isBusy)
                Button("Teach Your Mac Your Voice", systemImage: "person.wave.2") { phone.train() }.disabled(!phone.canTrain)
                Button("App Language", systemImage: "globe") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                Menu("Live Screen", systemImage: "macbook") {
                    Picker("Scroll Distance", selection: $scrollDistance) { sizes }.pickerStyle(.menu)
                    Picker("Caption Size", selection: $captionSize) { sizes }.pickerStyle(.menu)
                }
                Button("Help", systemImage: "questionmark.circle") { showsHelp = true }
                Divider()
                Button("Remove This Mac…", systemImage: "trash", role: .destructive) { asksToRemove = true }
            }
            .confirmationDialog("Remove \(phone.ui.macName ?? "")?", isPresented: $asksToRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { phone.unpair() }
            } message: { Text("This iPhone can’t talk to it anymore until you scan a new code.") }
        }
    }
}

private struct Welcome: View {
    var body: some View {
        ContentUnavailableView {
            Label { Text("What should your Mac do?") } icon: { GlassMark(width: 120) }
        } description: { Text("Hold the button while you talk, or tap it and just talk.") }
        .allowsHitTesting(false)
    }
}

private struct Conversation: View {
    @Environment(Phone.self) private var phone
    @Environment(\.openURL) private var openURL

    var body: some View {
        let ui = phone.ui, state = ui.state
        VStack(alignment: .leading, spacing: 16) {
            if !phone.alerts.isEmpty {
                ForEach(phone.alerts) { alert in Label(alert.text, systemImage: "checkmark.circle").textSelection(.enabled) }
                Button("Clear Alerts") { phone.clearAlerts() }
            }
            if let heard = state?.heard {
                Text("“\(heard)”").font(.title3).foregroundStyle(.secondary).accessibilityLabel("You said: \(heard)")
            }
            if state?.confirm == nil, let reply = state?.question ?? state?.reply {
                Text(reply).font(reply.count < 140 ? .title2.weight(.semibold) : .body).textSelection(.enabled)
                if ui.canRepeat && !ui.isSpeaking && !ui.isListening {
                    Button("Play Again", systemImage: "play.fill") { phone.playAgain() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            if let notice = ui.notice {
                VStack(alignment: .leading, spacing: 12) {
                    Label(notice.text, systemImage: "info.circle.fill").font(.callout)
                    if let unsent = notice.unsent { Button("Send Again") { phone.sendAgain(unsent) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
                    if notice.needsSettings { Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.fill.tertiary, in: .rect(cornerRadius: 24))
            }
        }
        .animation(.smooth, value: ui)
    }
}

/// Light from below that follows the voice, for the glass to play with.
struct Glow: View {
    @Environment(Phone.self) private var phone
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        let isOn = phone.ui.isListening || phone.ui.inConversation || phone.training?.isUnderway == true, voice = isStill ? 0 : phone.level
        EllipticalGradient(colors: [.coral.opacity(isOn ? 0.55 : 0.22), .clear], center: .bottom, startRadiusFraction: 0, endRadiusFraction: 0.9)
            .frame(height: 420)
            .scaleEffect(y: 1 + voice * 0.5, anchor: .bottom)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea()
            .animation(.smooth(duration: 0.4), value: isOn)
            .animation(.smooth(duration: 0.15), value: voice)
            .accessibilityHidden(true)
    }
}
