import LocalAuthentication
import SwiftUI

/// Teaches the Mac its user's voice through this iPhone, one sentence at a time.
/// shortcut: VoiceOver would read the sentence into the microphone, so it isn't announced; add a pause for it if somebody needs this with VoiceOver.
struct VoiceScreen: View {
    let training: Training
    @Environment(Phone.self) private var phone
    @Environment(\.scenePhase) private var scenePhase
    @State private var asksToLeave = false
    @AppStorage("pauseVoiceLearning") private var paused = false

    var body: some View {
        NavigationStack {
            page
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scenePadding()
                .background { Glow() }
                .navigationTitle("Teach Your Mac Your Voice")
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { if training.isUnderway { asksToLeave = true } else { phone.endTraining() } }
                    }
                }
        }
        .alert(training.isSaved ? "Training Complete" : "Stop the training?", isPresented: $asksToLeave) {
            Button("Keep Going", role: .cancel) {}
            Button("Leave", role: training.isSaved ? nil : .destructive) { phone.endTraining() }
        } message: {
            if training.isSaved { Text(Self.saved) } else { Text("Nothing from this round is saved yet. If you leave now, you’ll have to read the sentences again.") }
        }
        .task { await training.look() }
        .onChange(of: asksToLeave || scenePhase != .active, initial: true) { training.isPaused = $1 }
        .onChange(of: training.isUnderway, initial: true) { UIApplication.shared.isIdleTimerDisabled = $1 }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sensoryFeedback(.success, trigger: training.isSaved) { $1 }
    }

    private static let saved: LocalizedStringKey = "Your voice is saved. Only the short test is missing, and you can skip it."

    @ViewBuilder private var page: some View {
        switch training.stage {
        case .before: before
        case .checking: ProgressView()
        case .saving: ProgressView("Saving your voice…")
        case .learned:
            Finished(title: "Training Complete") { Text("Your voice is saved. Your Mac now knows it on this iPhone. Next come 4 sentences to test it.") }
        case let .sentence(text, number, count, isTest, again):
            VStack(spacing: 24) {
                ProgressView(value: Double(number - 1), total: Double(count)) {
                    if isTest { Text("Test \(number) of \(count)") } else { Text("\(number) of \(count)") }
                }
                ScrollView { Text(verbatim: text).font(.largeTitle.weight(.semibold)).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 40) }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center)
                if let again { Label(again, systemImage: "arrow.counterclockwise").foregroundStyle(.red) }
                Image(systemName: "mic.fill").font(.largeTitle).foregroundStyle(Color.coral).accessibilityHidden(true)
            }
        case let .over(known, before, tests):
            VStack(spacing: 24) {
                Finished(title: "Training Complete") {
                    Text("Your Mac recognized you in \(known) of \(tests) new sentences.")
                    Text("With only what it knew before, it would have been \(before) of \(tests).")
                }
                action("Done") { phone.endTraining() }
            }
        case let .failed(why):
            VStack(spacing: 24) {
                ContentUnavailableView {
                    Label("Training Stopped", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: why)
                    if training.isSaved { Text(Self.saved) }
                }
                if training.isReady { action("Try Again") { training.begin() } } else { action("Done") { phone.endTraining() } }
            }
        }
    }

    private var before: some View {
        @Bindable var training = training
        return VStack(spacing: 24) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let state = training.state, let learning = state.learning {
                        if learning {
                            Toggle("Pause learning on this iPhone", isOn: $paused)
                            LabeledContent("Requests learned on this iPhone") { Text(verbatim: String(state.learnedRequests ?? 0)) }
                            Text("Your Mac learns from clear requests while both devices are unlocked. It keeps a voice average for this iPhone. Reset it in My voice on your Mac.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("To learn from requests, turn on Learn from voice requests in My voice on your Mac.").foregroundStyle(.secondary)
                        }
                        Divider()
                    }
                    if let trained = training.trained { TrainedLine(trained: trained) } else {
                        Text("A voice sounds different through a phone. Read some sentences aloud, about two minutes, so that your Mac knows yours here too.")
                    }
                    Text("You’ll see one sentence at a time. Hold the iPhone as you usually do, read it aloud, then wait for the next. First come 12 short and long ones, then 4 to test it.\n\nThe recordings only go to your Mac, which forgets them afterwards. It keeps what your voice is like and three seconds of it.")
                    if training.state?.isUsed == false {
                        Text("Your Mac listens to everyone at the moment, so this only matters once you choose “Only me” there.").foregroundStyle(.secondary)
                    }
                    if training.isReady { Toggle("I also speak Mandarin", isOn: $training.mandarin) } else {
                        HStack(spacing: 12) {
                            ProgressView()
                            if let trouble = training.trouble { Text(verbatim: trouble) } else { Text("Looking for your Mac") }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            action(training.trained == nil ? "Begin" : "Train Again") { training.begin() }.disabled(!training.isReady)
        }
    }

    private func action(_ title: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).tint(.coral)
    }
}

private struct Finished<Details: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let details: Details

    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        } description: { details }
    }
}

private struct TrainedLine: View {
    let trained: Trained

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text("Your Mac knows your voice on this iPhone").font(.headline)
                if let at = trained.at { Text("Trained: \(at.formatted(.relative(presentation: .named))).").foregroundStyle(.secondary) }
                if trained.tests > 0 { Text("Recognized you in \(trained.known) of \(trained.tests) test sentences.").foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        .accessibilityElement(children: .combine)
    }
}

/// Nil if the owner of this iPhone holds it, otherwise why that isn't certain, or "" if they changed their mind.
func askForOwner() async -> String? {
    #if targetEnvironment(simulator)   // has neither a face nor a passcode; a real iPhone never contains this
    if ProcessInfo.processInfo.environment["JARVIS_OWNER"] != nil { return nil }
    #endif
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
        return String(localized: "Set up a passcode on this iPhone first. Without one it can’t tell that it’s you.")
    }
    let isOwner = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "This changes how your Mac is guarded."))) == true
    return isOwner ? nil : ""
}
