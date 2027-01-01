import SwiftUI

@main struct JarvisApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let phone = Phone.shared

    init() {
        TalkIntent.talk = { await Phone.shared.pressOutside() }
        HandsFreeIntent.start = { await Phone.shared.startOutside() }
        HandsFreeIntent.setup = { Phone.shared.asksToListen = true }
        FinishTalkIntent.finish = { Phone.shared.finishFromIsland() }
        EndHandsFreeIntent.endListening = { Phone.shared.micOffFromIsland() }
        StopIntent.stop = { await Phone.shared.stopOutside() }
    }

    var body: some Scene {
        WindowGroup { Root().environment(phone) }
            .onChange(of: scenePhase, initial: true) { phone.isInFront = scenePhase != .background }
            .backgroundTask(.appRefresh(Phone.newsTask)) { await Phone.shared.refresh() }
    }
}

struct Root: View {
    @Environment(Phone.self) private var phone
    @State private var link: PairingLink?   // waits for a yes
    @State private var isConnecting = false
    @State private var problem: String?

    static let disclosure: LocalizedStringResource = "Jarvis sends your device name, voice and typed requests to your Mac over an encrypted connection. Direct pairing uses iroh. Relays can see network addresses, timing and data volume. Aurafall may share transcripts, text, screenshots and files with the AI service selected on your Mac (Anthropic, DeepSeek, Kimi, OpenRouter or a custom service) and, if enabled, OpenAI to perform tasks. Pair only your own Mac. Remove it to stop sharing."

    var body: some View {
        Group {
            if let old = phone.pending {
                ScrollView {
                    VStack(spacing: 20) {
                        Text(old.name).font(.title)
                        Text(Self.disclosure)
                        Button("Agree and Connect") { phone.acceptPrevious() }.buttonStyle(.borderedProminent)
                        Button("Remove", role: .destructive) { phone.discardPrevious() }
                    }.padding()
                }
            } else if phone.ui.macName != nil { TalkScreen() } else { PairScreen(isConnecting: isConnecting, problem: problem, ask: { link = $0 }) }
        }
        .animation(.smooth, value: phone.ui.macName == nil)
        .sensoryFeedback(.success, trigger: phone.ui.macName) { old, new in old == nil && new != nil }
        .onChange(of: phone.sharedPair, initial: true) { _, shared in
            guard let shared else { return }
            phone.sharedPair = nil
            link = shared
        }
        .onOpenURL { url in
            if url.absoluteString == "jarvis://talk" { return }
            link = PairingLink(in: url.absoluteString)
            if link == nil { problem = String(localized: "This isn’t a code from Aurafall.") }
        }
        // Any web page can open a link, so connecting takes a yes.
        .alert("Connect to Your Mac?", isPresented: .init { link != nil } set: { if !$0 { link = nil } }, presenting: link) { link in
            Button("Cancel", role: .cancel) {}
            Button("Agree and Connect") { connect(link) }
        } message: { link in
            Text(link.host + "\n\n" + String(localized: Self.disclosure))
        }
        .alert("Couldn’t Connect", isPresented: .init { problem != nil && phone.ui.macName != nil } set: { if !$0 { problem = nil } }) {} message: { Text(problem ?? "") }
    }

    private func connect(_ link: PairingLink) {
        guard !isConnecting else { return }
        isConnecting = true
        problem = nil
        Task {
            problem = await phone.pair(link)
            isConnecting = false
        }
    }
}
