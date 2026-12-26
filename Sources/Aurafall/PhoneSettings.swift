import CoreImage.CIFilterBuiltins
import SwiftUI

/// Turning the phone link on, getting it connected, and which phones may use it.
struct PhoneSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var link = PhoneLink.shared
    @State private var leaving: PairedPhone?
    private static let recheck: Duration = .seconds(4)

    var body: some View {
        Form {
            Section {
                Toggle("Use \(AppName.current) from my phone", isOn: $settings.phoneLink)
                    .onChange(of: settings.phoneLink) { link.applySetting() }
                Text("A paired phone can do everything \(AppName.current) can: see your screen, and click and type on this Mac. Only pair your own phones. Requests travel over your private Tailscale network, never the open internet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.phoneLink {
                Section("Connection") {
                    if let problem = link.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember) } else { ConnectionRow(state: link.connection) }
                }
                if link.connection == .ready { Section("Pair a phone") { PairingCard(link: link, phones: link.phones) } }
                ChineseSettings()
            }
            if !link.phones.all.isEmpty {
                Section("Paired phones") { ForEach(link.phones.all) { row($0) } }
            }
        }
        .formStyle(.grouped)
        .task(id: settings.phoneLink) {
            // While the user is putting the connection right, notice it soon.
            while settings.phoneLink, !Task.isCancelled {
                if link.connection != .ready { await link.look().value }
                try? await Task.sleep(for: Self.recheck)
            }
        }
        .onDisappear { link.phones.endCode() }
        .confirmationDialog("Remove \(leaving?.name ?? "this phone")?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, presenting: leaving) { phone in
            Button("Remove", role: .destructive) { link.remove(phone.id) }
        } message: { _ in Text("It can't use this Mac any more, and what it asked for stops. You can pair it again later.") }
    }

    private func row(_ phone: PairedPhone) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Brand.coral).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(phone.name)
                Text("Last used \(phone.lastUsed.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove") { leaving = phone }.accessibilityLabel("Remove \(phone.name)")
        }
    }
}

/// How the connection is, and the one thing to do next.
private struct ConnectionRow: View {
    let state: Tailscale.State

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if state == .checking { ProgressView().controlSize(.small) } else {
                Image(systemName: state == .ready ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(state == .ready ? .green : .secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                Text(info.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            if let (title, page) = info.next { Button(title) { NSWorkspace.shared.open(page) }.buttonStyle(.glass) }
        }
    }

    private static let app = URL(fileURLWithPath: "/Applications/Tailscale.app")
    private var info: (title: String, detail: String, next: (String, URL)?) {
        switch state {
        case .checking: ("Connecting…", "Looking for Tailscale on this Mac.", nil)
        case .notInstalled: ("Tailscale is missing", "It connects your phone and this Mac privately, wherever you are. It's free for personal use. Install it here and on your phone, with the same account.",
                             ("Get Tailscale", URL(string: "https://tailscale.com/download/mac")!))
        case .signedOut: ("Tailscale needs you to sign in", "Use the same account here and on your phone.", ("Open Tailscale", Self.app))
        case .off: ("Tailscale is off", "Turn it on in its menu at the top of the screen.", ("Open Tailscale", Self.app))
        case .needsApproval: ("This Mac is waiting for approval", "Approve it in Tailscale's admin page.", ("Open the page", URL(string: "https://login.tailscale.com/admin/machines")!))
        case .needsHTTPS(let page): ("One switch is left", "Turn on HTTPS certificates for your Tailscale network. Without them, phones don't allow a microphone. Your Mac's name will then be listed publicly, as with every certificate.",
                                     ("Turn on HTTPS", page))
        case .taken: ("Tailscale already shares something else", "This Mac's address leads to another app, and \(AppName.current) won't replace it. To see it, run “tailscale serve status” in Terminal.", nil)
        case .failed(let why): ("Tailscale couldn't connect", why, ("Open Tailscale", Self.app))
        case .ready: ("Ready", "Phones with Tailscale on reach this Mac from anywhere, as long as it's awake.", nil)
        }
    }
}

private struct PairingCard: View {
    @ObservedObject var link: PhoneLink
    @ObservedObject var phones: PairedPhones

    var body: some View {
        if let code = phones.code, let address = link.pairingLink {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                let left = Int(code.expires.timeIntervalSince(time.date))
                if left > 0 {
                    VStack(spacing: 10) {
                        QRCode(text: address).frame(width: 220, height: 220)
                        Text("Point your phone's camera at it. Tailscale has to be on there too.").multilineTextAlignment(.center)
                        Text("Or type this code: \(Text(Self.spaced(code.text)).monospaced().bold())").textSelection(.enabled)
                        Text("Works once, for another \(left / 60):\(String(format: "%02d", left % 60))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                } else { start("That code is too old.") }
            }
        } else { start(phones.isBlocked ? "Someone tried too many wrong codes, so that one no longer works." : "Show a code that lets one more phone in.") }
    }

    private func start(_ text: String) -> some View {
        HStack {
            Text(text).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Show a code") { phones.newCode() }.buttonStyle(.glassProminent)
        }
    }

    private static func spaced(_ code: String) -> String { code.prefix(5) + "-" + code.dropFirst(5) }
}

struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            // Black on white with a margin in dark mode too, or cameras can't read it.
            Image(decorative: image, scale: 1).interpolation(.none).resizable().padding(14).background(.white, in: .rect(cornerRadius: 18))
                .accessibilityElement().accessibilityLabel("Code to pair a phone").accessibilityAddTraits(.isImage)
        }
    }

    nonisolated static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
