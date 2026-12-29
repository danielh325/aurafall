import SwiftUI

/// What a new phone needs: Tailscale, and the code from the Mac.
struct PairScreen: View {
    var isConnecting: Bool
    var problem: String?
    var ask: (PairingLink) -> Void

    @Environment(Phone.self) private var phone
    @State private var practice = false
    @State private var scanned: PairingLink?
    @State private var isScanning = false
    @State private var showsHelp = false
    @State private var isWrongLink = false
    @State private var isForAndroid = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 40) {
                    VStack(spacing: 20) {
                        GlassMark(width: 132)
                        Text("Connect to Your Mac").font(.largeTitle.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    }
                    Button("Practice confirmations") { practice = true }
                    if let why = problem ?? phone.ui.notice?.text {
                        Label(why, systemImage: "exclamationmark.triangle.fill").font(.callout).padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 24))
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        Step("network", "Turn On Tailscale", "Use the same account on this iPhone and on your Mac. [Get Tailscale](https://apps.apple.com/app/tailscale/id1470499037)")
                        Step("macbook", "Show a Code on Your Mac", "In Aurafall, open Settings › Phone, switch it on and click “Show a code”.")
                        Step("qrcode.viewfinder", "Scan It Here", "The code works once, for 5 minutes.")
                    }
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaBar(edge: .bottom) { buttons }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Help", systemImage: "questionmark") { showsHelp = true } } }
        }
        .sheet(isPresented: $practice) { Practice() }
        .sheet(isPresented: $showsHelp) { HelpScreen() }
        .sheet(isPresented: $isScanning, onDismiss: {
            if let scanned { ask(scanned) }
            scanned = nil
        }) { ScanScreen { if scanned == nil { scanned = $0 } } }
        .alert("This Isn’t a Link from Aurafall", isPresented: $isWrongLink) {} message: { Text("The right one ends in #pair= and a code.") }
        .alert("Couldn’t Connect", isPresented: $isForAndroid) {} message: { Text(PairingLink.forAndroid) }
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            Button { isScanning = true } label: {
                Group { if isConnecting { ProgressView() } else { Text("Scan Code").fontWeight(.semibold) } }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .disabled(isConnecting)
            PasteButton(payloadType: String.self) { texts in
                Task { @MainActor in
                    if let link = texts.lazy.compactMap({ PairingLink(in: $0) }).first { return ask(link) }
                    if texts.contains(where: PairingLink.isForAndroid) { isForAndroid = true } else { isWrongLink = true }
                }
            }
            .buttonBorderShape(.capsule)
            .tint(.gray)
        }
        .controlSize(.extraLarge)
        .frame(maxWidth: 480)
        .padding(.horizontal, 32)
        .padding(.bottom, 8)
    }
}

private struct Step: View {
    var symbol: String
    var title: LocalizedStringKey
    var text: LocalizedStringKey

    init(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) { (self.symbol, self.title, self.text) = (symbol, title, text) }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            Image(systemName: symbol).font(.title).foregroundStyle(.tint).frame(width: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
