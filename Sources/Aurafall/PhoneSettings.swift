import CoreImage.CIFilterBuiltins
import SwiftUI

/// Turning the phone link on, getting it connected, and which phones may use it.
struct PhoneSettings: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var link = PhoneLink.shared
    @ObservedObject private var session = Session.shared
    @State private var handoff: String?
    @State private var leaving: PairedPhone?
    fileprivate static let recheck: Duration = .seconds(4)

    var body: some View {
        Form {
            PhonePreview(enabled: settings.phoneLink, ready: link.isReachable, paired: !link.phones.all.isEmpty)
            Section {
                Toggle("Use \(AppName.current) from my phone", isOn: $settings.phoneLink)
                    .onChange(of: settings.phoneLink) { link.applySetting() }
            } footer: {
                Hint("A paired phone controls this Mac. Only pair your own.",
                     more: "It can do everything \(AppName.current) can: see your screen, click and type. Everything between the two is encrypted.")
            }
            if settings.phoneLink {
                Section {
                    if let problem = link.problem { Label(Interface.text(problem), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember) } else {
                        Toggle("Connect without Tailscale", isOn: $settings.directLink).onChange(of: settings.directLink) { Task { await link.applyDirect() } }
                        if settings.directLink { DirectRow(state: link.direct.state) }
                        // Once phones get here by themselves, Tailscale is only worth a word if it is there as well.
                        if !settings.directLink || link.connection == .ready { ConnectionRow(state: link.connection, isSecond: settings.directLink) }
                    }
                } header: { Text("Connection") } footer: {
                    Hint("Your phone needs \(AppName.current) for iPhone or Android 2.2 or newer, and no other app or account.",
                         more: "The two find each other with iroh. Where there is no direct way between them, one of its free relays passes the encrypted data on. It can't read any of it, but sees addresses, times and amounts.")
                }
            }
            if !link.phones.all.isEmpty {
                Section("Paired phones") {
                    ForEach(link.phones.all) { phone in
                        row(phone)
                        if phone.platform == "ios" { PhoneUnlockRow(phone: phone, phones: link.phones, access: link.faceID) }
                    }
                    if let handoff { Hint("\(handoff)") }
                }.onChange(of: session.reply) { _, _ in handoff = nil }
            }
            if settings.phoneLink {
                if link.isReachable { Section("Pair a phone") { PairingCard(link: link, phones: link.phones) } }
                ChineseSettings()
            }
        }
        .settingsPage("Phone")
        .task(id: settings.phoneLink) {
            // While the user is putting the connection right, notice it soon.
            while settings.phoneLink, !Task.isCancelled {
                if !link.isReachable { await link.look().value }
                try? await Task.sleep(for: Self.recheck)
            }
        }
        .onDisappear { link.phones.endCode() }
        .confirmationDialog("Remove \(leaving?.name ?? tr("this phone"))?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, presenting: leaving) { phone in
            Button("Remove", role: .destructive) { link.remove(phone.id) }
        } message: { _ in Text("It can't use this Mac any more, and what it asked for stops. You can pair it again later.") }
    }

    private func row(_ phone: PairedPhone) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Brand.coral).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(phone.name)
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    switch phone.device.flatMap({ link.direct.way(of: $0) }) {
                    case .direct: Text("Connected directly")
                    case .relay: Text("Connected through a relay")
                    case nil: Text("Last used \(phone.lastUsed.formatted(.relative(presentation: .named)))")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if link.isReachable, session.phase == .idle, session.reply?.isEmpty == false {
                Button("Send last reply") {
                    handoff = link.shareLastReply(with: phone.id) ? tr("Reply available to \(phone.name)") : tr("Couldn’t share. Wait for the current request to finish.")
                }
                    .accessibilityLabel("Send the last reply to \(phone.name)")
            }
            Button("Remove") { leaving = phone }.accessibilityLabel("Remove \(phone.name)")
        }
    }
}

private struct DirectRow: View {
    let state: DirectLink.State

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            switch state {
            case .off, .connecting: ProgressView().controlSize(.small)
            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.ember).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Interface.text(title))
                Text(Interface.text(detail)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
    private var title: String { switch state { case .off, .connecting: "Connecting…"; case .ready: "Ready"; case .failed: "That didn't work" } }
    private var detail: String {
        switch state {
        case .off, .connecting: "This Mac has to be online."
        case .ready: "Works from anywhere while this Mac is awake."
        case .failed(let why): "\(Interface.text(why)) \(tr("Turn it off and on again."))"
        }
    }
}

/// How the connection through Tailscale is, and the one thing to do next.
private struct ConnectionRow: View {
    let state: Tailscale.State
    var isSecond = false   // beside the direct one

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if state == .checking { ProgressView().controlSize(.small) } else {
                Image(systemName: state == .ready ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(state == .ready ? .green : .secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Interface.text(info.title))
                Text(Interface.text(info.detail)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            if let (title, page) = info.next { Button(Interface.text(title)) { NSWorkspace.shared.open(page) }.buttonStyle(.glass) }
        }
    }

    private static let app = URL(fileURLWithPath: "/Applications/Tailscale.app")
    private var info: (title: String, detail: String, next: (String, URL)?) {
        switch state {
        case .checking: ("Connecting…", "Looking for Tailscale on this Mac.", nil)
        case .notInstalled: ("Tailscale is missing", "It connects your phone privately, for free. Install it here and there, with the same account.",
                             ("Get Tailscale", URL(string: "https://tailscale.com/download/mac")!))
        case .signedOut: ("Tailscale needs you to sign in", "Use the same account here and on your phone.", ("Open Tailscale", Self.app))
        case .off: ("Tailscale is off", "Turn it on in its menu at the top of the screen.", ("Open Tailscale", Self.app))
        case .needsApproval: ("This Mac is waiting for approval", "Approve it in Tailscale's admin page.", ("Open the page", URL(string: "https://login.tailscale.com/admin/machines")!))
        case .needsHTTPS(let page): ("One switch is left", "Phones only allow a microphone with Tailscale's HTTPS certificates. They list your Mac's name publicly.",
                                     ("Turn on HTTPS", page))
        case .taken: ("Tailscale already shares something else", "Another app uses this Mac's address. To see it, run “tailscale serve status” in Terminal.", nil)
        case .failed(let why): ("Tailscale couldn't connect", why, ("Open Tailscale", Self.app))
        case .ready: isSecond ? ("Tailscale works too", "Phones use it if they can't get here directly.", nil) : ("Ready", "Works from anywhere while this Mac is awake.", nil)
        }
    }
}

private struct PairingCard: View {
    @ObservedObject var link: PhoneLink
    @ObservedObject var phones: PairedPhones
    @State private var usesDirect = true

    /// Browsers and older iPhones use Tailscale.
    @ViewBuilder private func way(_ code: String) -> some View {
        if link.direct.ticket != nil, usesDirect, let address = link.pairingLink {
            QRCode(text: address).frame(width: 220, height: 220)
            Text("Open \(AppName.current) on your phone and tap Scan the code.").multilineTextAlignment(.center)
            Button("Or copy the link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(address, forType: .string) }.buttonStyle(.link)
        } else if let address = link.tailscaleLink {
            QRCode(text: address).frame(width: 220, height: 220)
            Text("Scan it with your phone. Tailscale has to be on there too.").multilineTextAlignment(.center)
            Text("Or type this code: \(Text(Self.spaced(code)).monospaced().bold())").textSelection(.enabled)
        } else {
            ConnectionRow(state: link.connection, isSecond: true)   // says what is missing
                .task { while !Task.isCancelled { await link.look().value; try? await Task.sleep(for: PhoneSettings.recheck) } }   // the page itself only looks as long as no phone can get here at all
        }
    }

    var body: some View {
        if let code = phones.code, link.pairingLink != nil {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                let left = Int(code.expires.timeIntervalSince(time.date))
                if left > 0 {
                    VStack(spacing: 10) {
                        if link.direct.ticket != nil {
                            Picker("Phone", selection: $usesDirect) { Text("Phone app").tag(true); Text("Tailscale or browser").tag(false) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                        way(code.text)
                        Text("Works once, for another \(left / 60):\(String(format: "%02d", left % 60))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                } else { start("That code is too old.") }
            }
        } else { start(phones.isBlocked ? "Too many wrong tries. That code no longer works." : "Lets one more phone in.") }
    }

    private func start(_ text: String) -> some View {
        HStack {
            Hint("\(Interface.text(text))")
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

    private nonisolated static let context = CIContext()

    nonisolated static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { context.createCGImage($0, from: $0.extent) }
    }
}
