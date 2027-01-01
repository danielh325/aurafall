import AppIntents
import SwiftUI

struct HelpScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Phone.self) private var phone

    var body: some View {
        NavigationStack {
            List {
                Section("Talking") {
                    Text("Hold the button while you talk and let go to send. Or tap it and just talk: it sends when you pause, or when you tap again.")
                }
                Section("Dynamic Island") {
                    Text("Tap the waveform in Jarvis and choose Start Listening. Switch apps and say “Hey Jarvis”. Hold the Dynamic Island for controls.")
                    Text("Say “Bye Jarvis” for standby. Tap Mic Off to turn off the microphone. Calls or the eight-hour system limit can end a session.")
                    Text("Add Start Hands-Free to Control Center to start again without opening Jarvis.")
                }
                Section("Without Opening the App") {
                    Text("Add the Talk control to Control Center or your Lock Screen, or choose it for the Action button. Two soft notes mean it’s listening. It also works while your iPhone is locked, so anyone who holds it can use it.")
                    SiriTipView(intent: TalkIntent()).siriTipViewStyle(.automatic)
                    ShortcutsLink().shortcutsLinkStyle(.automatic)
                }
                Section("English or Chinese") {
                    Text("Choose Automatic in More to detect Mandarin and English on compatible Macs. You can also choose a language manually. On your Mac, switch on Understand Chinese in Aurafall’s settings first.")
                }
                Section("If It Can’t Find Your Mac") {
                    Text("Keep your Mac awake with Aurafall open. If you paired through Tailscale, turn it on on both devices.")
                }
                Section("How It Has Worked") {
                    if phone.tally.seconds > 0 {
                        Text("Listened for \(Duration.seconds(phone.tally.seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide))). “Hi Jarvis” heard: \(phone.tally.greetings). Not answered by your Mac: \(phone.tally.unanswered).")
                    }
                    NavigationLink("What Happened Lately") { DiaryList() }
                }
                Section("Keep It Running") {
                    Text("If you swipe Jarvis away in the app switcher, hands-free ends and no alerts arrive until you open it again. To get alerts while it’s closed, allow notifications and Background App Refresh in Settings. iOS decides when Jarvis may look for them, and Low Power Mode pauses that.")
                    Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
                Section("Privacy Policy") {
                    Text(Root.disclosure)
                    Text("If you enable Check Uncertain Greetings on Mac, up to two seconds of nearby audio may go to your paired Mac to check the wake phrase. Practice recordings stay on this iPhone.")
                    Text("The camera scans codes locally. Talk can record from the Lock Screen. Hands-free listens locally for “Hi Jarvis” and sends speech during a conversation. Replies and screen previews come from your Mac. The pairing key stays in Keychain until removal. Remove this phone on the Mac too if offline. Mac history and provider records are separate. Manage them on the Mac and with those services. Close private windows first. Reopen Jarvis if a long reply pauses in the background.")
                }
                Section("About") {
                    Text("Jarvis is based on Aurafall by Eunchan (Daniel) Hwang, which is open source under the MIT license.")
                    NavigationLink("License") { ScrollView { Text(license).font(.footnote).scenePadding() }.navigationTitle("License") }
                }
            }
            .navigationTitle("Help")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
    }

    private var license: String {
        ["LICENSE", "SileroVAD.txt"].compactMap { Bundle.main.url(forResource: $0, withExtension: nil) }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
    }
}

private struct DiaryList: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        let entries = phone.diary.entries
        List {
            Section {
                Text("If “Hi Jarvis” or “Bye Jarvis” doesn’t work, look here right after. This list has no sound and no words, and it stays on this iPhone unless you share it.")
                if !entries.isEmpty {
                    ShareLink("Share the List", item: phone.diary.text(about: about))
                    Button("Clear", role: .destructive) { phone.diary.clear() }
                }
            }
            Section {
                if entries.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(Array(entries.prefix(40).enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading) {
                        Text(entry.text).foregroundStyle(entry.kind.isTrouble ? Color.red : .primary)
                        Text(entry.at.formatted(date: .abbreviated, time: .standard)).font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle("What Happened Lately")
    }

    private var about: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return "\(UIDevice.current.model), iOS \(UIDevice.current.systemVersion), Jarvis \(version)"
    }
}
