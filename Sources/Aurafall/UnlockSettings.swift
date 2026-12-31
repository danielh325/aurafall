import SwiftUI

/// Lets the owner's voice unlock this Mac, and keeps the password that takes.
struct UnlockSettings: View {
    @ObservedObject var unlock = Unlock.shared
    @ObservedObject private var voice = VoiceCheck.shared
    @EnvironmentObject private var settings: AppSettings
    @State private var password = ""
    @State private var isBusy = false
    @State private var news: (text: String, isGood: Bool)?

    var body: some View {
        Section {
            if unlock.isOn, unlock.knowsVoice || !voice.isOn {
                HStack {
                    Label("Password saved", systemImage: "lock.open")
                    Spacer()
                    if isBusy { ProgressView().controlSize(.small) }
                    Button("Try it") { run { await unlock.tryOut() } done: { "It works." } }
                    Button("Remove", role: .destructive) { run { try await updatePassword(""); return nil } done: { "Removed." } }
                }
                .disabled(isBusy)
            } else if voice.isOn {
                HStack {
                    SecureField("Password of this Mac", text: $password, prompt: Text("Type it here")).onSubmit(save)
                    Button("Save", action: save).disabled(password.isEmpty)
                }
                .disabled(isBusy)
            } else { Text("Choose Only me and record your voice first.").foregroundStyle(.secondary) }
            if let news { Text(Interface.text(news.text)).font(.caption).foregroundStyle(news.isGood ? AnyShapeStyle(.green) : AnyShapeStyle(.red)) }
        } header: { Text("Unlock with my voice") } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if unlock.isOn, voice.isOn, !unlock.knowsVoice { Hint("Your voice was recorded again, so type the password once more.", icon: "exclamationmark.circle") }
                if unlock.isOn, !voice.isOn { Hint("Nothing unlocks this Mac until you choose Only me or People I add.", icon: "exclamationmark.circle") }
                if unlock.isOn || voice.isOn {
                    Hint(settings.wakeByName ? "Say “Hey \(settings.wakeName), unlock my Mac” here or into your paired phone." : "Say “Hey \(settings.wakeName), unlock my Mac” into your paired phone.",
                         more: "Say it in one breath. At the Mac it also needs Listen for its name, in Speech. **Try it** locks the screen and unlocks it a few seconds later, so have your password at hand the first time. After a restart you have to sign in yourself once.")
                    Hint("A good recording or an AI copy of your voice can unlock it too.",
                         more: "The password stays in this Mac's Keychain, is only typed on the lock screen, and never goes to an AI.", icon: "exclamationmark.triangle")
                }
            }
        }
    }

    private func updatePassword(_ value: String) async throws {
        try await unlock.save(value)
        let link = PhoneLink.shared
        link.faceID.reset()
        for phone in link.phones.all where phone.unlockKey != nil {
            link.phones.setUnlockKey(nil, for: phone.id)
        }
    }

    private func save() {
        guard !password.isEmpty else { return }
        let new = password
        password = ""
        run { try await updatePassword(new); return nil } done: { "Saved. Now try it." }
    }

    /// `work` returns what went wrong, or nil.
    private func run(_ work: @escaping () async throws -> String?, done: @escaping () -> String) {
        (isBusy, news) = (true, nil)
        Task {
            let problem: String?
            do { problem = try await work() } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
            (isBusy, news) = (false, (problem ?? done(), problem == nil))
        }
    }
}
