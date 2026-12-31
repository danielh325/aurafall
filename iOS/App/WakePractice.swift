import SwiftUI

struct WakePractice: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var shapes: [PersonalWake.Shape] = []
    @State private var recording: Task<Void, Never>?
    @State private var message: LocalizedStringKey?
    @State private var finished = false
    @State private var asking = false
    private let prompts = PersonalWake.prompts

    var body: some View {
        @Bindable var phone = phone
        NavigationStack {
            Form {
                Section {
                    Toggle("Check Uncertain Greetings on Mac", isOn: $phone.checkGreetings)
                } footer: {
                    Text("For this session, send up to two seconds of a possible greeting to your paired Mac. This can include nearby speech. Practice recordings stay here.")
                }
                Section {
                    if !finished {
                        ProgressView(value: Double(shapes.count), total: Double(prompts.count))
                        Text("Phrase \(shapes.count + 1) of \(prompts.count)").foregroundStyle(.secondary)
                        Text(verbatim: prompts[shapes.count]).font(.largeTitle.bold())
                        Button(recording == nil ? "Record Phrase" : "Listening…", systemImage: "mic.fill") { record() }
                            .buttonStyle(.glassProminent).disabled(recording != nil || phase != .active)
                    }
                    if let message { Text(message) }
                } header: { Text("Practice") } footer: {
                    Text("Tap Record Phrase, then read the words aloud. The last four phrases teach it what to ignore. Only sound patterns are saved on this iPhone. This doesn’t verify your identity.")
                }
                if phone.personalWake != nil {
                    Button("Forget My Wake Patterns", role: .destructive) { asking = true }.disabled(recording != nil)
                }
            }
            .navigationTitle("Hey Jarvis")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Forget My Wake Patterns?", isPresented: $asking) {
                Button("Forget", role: .destructive) {
                    do { try phone.setPersonalWake(nil); message = nil; finished = false; shapes = [] }
                    catch { message = "Couldn’t remove wake patterns." }
                }
            }
            .onChange(of: phase) { if phase == .background { recording?.cancel() } }
            .onDisappear { recording?.cancel() }
        }
    }

    private func record() {
        guard recording == nil else { return }
        message = nil
        recording = Task {
            defer { recording = nil }
            do {
                guard let example = try await phone.recordExample() else {
                    message = "Try again with a short, clear phrase."
                    return
                }
                let next = shapes + [example]
                if next.count < prompts.count { shapes = next; return }
                guard let profile = PersonalWake(next) else {
                    shapes = []
                    message = "The examples sounded too similar to other words. Nothing changed. Try again in a quiet room."
                    return
                }
                try phone.setPersonalWake(profile)
                finished = true
                shapes = []
                message = "Wake patterns saved on this iPhone."
            } catch {
                if !Task.isCancelled { message = "Check microphone access and try again." }
            }
        }
    }
}
