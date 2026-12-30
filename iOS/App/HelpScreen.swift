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
                if phone.tally.seconds > 0 {
                    Section("How It Has Worked") {
                        Text("Listened for \(Duration.seconds(phone.tally.seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide))). “Hi Jarvis” heard: \(phone.tally.greetings). Not answered by your Mac: \(phone.tally.unanswered).")
                    }
                }
                Section("Keep It Running") {
                    Text("If you swipe Jarvis away in the app switcher, hands-free ends and no alerts arrive until you open it again. To get alerts while it’s closed, allow notifications and Background App Refresh in Settings. iOS decides when Jarvis may look for them, and Low Power Mode pauses that.")
                    Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
                Section("Privacy Policy") {
                    Text(Root.disclosure)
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

    private var license: String { Bundle.main.url(forResource: "LICENSE", withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
}
