import CryptoKit
import LocalAuthentication
import SwiftUI

/// Pairing allows ordinary commands. Unlocking needs a second, locally approved key.
@MainActor
final class PhoneUnlock: ObservableObject {
    struct Offer: Equatable {
        let key: Data
        let expires: ContinuousClock.Instant
        var fingerprint: String { SHA256.hash(data: key).prefix(6).map { String(format: "%02X", $0) }.joined() }
    }

    @Published private(set) var offers: [UUID: Offer] = [:]
    private var challenges: [UUID: (bytes: Data, expires: ContinuousClock.Instant)] = [:]
    var now = { ContinuousClock.now }
    var ready = { Unlock.shared.isOn && Unlock.shared.knowsVoice && VoiceCheck.shared.isOn }
    var locked = { Unlock.shared.isLocked }
    var perform: () async -> String? = { await Unlock.shared.unlock() }

    func clear(_ id: UUID) {
        offers[id] = nil
        challenges[id] = nil
    }

    func reset() {
        challenges.removeAll()
        offers.removeAll()
    }

    func approve(_ offer: Offer, for id: UUID, phones: PairedPhones, authenticate: () async -> Bool) async -> Bool {
        guard !locked(), ready(), offers[id] == offer, offer.expires > now(), await authenticate(),
              !locked(), ready(), offers[id] == offer, offer.expires > now(),
              let phone = phones.all.first(where: { $0.id == id }), phone.unlockKey == nil else { return false }
        phones.setUnlockKey(offer.key, for: id)
        clear(id)
        return true
    }

    func answer(_ body: Data, from phone: PairedPhone) async -> PhoneAnswer {
        guard phone.platform == "ios", let fields = try? JSONDecoder().decode([String: Data].self, from: body) else {
            return .error(403, "Use Jarvis on your paired iPhone.")
        }
        guard ready() else { return .error(409, "First set up Unlock with my voice in \(AppName.current) → Settings → My voice on the Mac.") }
        if let key = fields["key"], fields.count == 1 {
            guard (try? P256.Signing.PublicKey(x963Representation: key)) != nil else { return .error(400, "Invalid key.") }
            guard let approved = phone.unlockKey else {
                guard !locked() else { return .error(409, "Unlock your Mac locally once to set up Face ID.") }
                offers[phone.id] = Offer(key: key, expires: now() + .seconds(120))
                return .json(["approval": true])
            }
            guard key == approved else { return .error(403, "Remove Face ID for this iPhone in Mac Settings → Phone, then set it up again.") }
            guard locked() else { return .json(["unlocked": true]) }
            let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            challenges[phone.id] = (nonce, now() + .seconds(20))
            return .json(["challenge": nonce.base64EncodedString()])
        }

        // Consume before any await, including on an invalid signature. Never accept a phone's assertion alone.
        guard fields.count == 1, let raw = fields["signature"], let approved = phone.unlockKey,
              let challenge = challenges.removeValue(forKey: phone.id), challenge.expires > now(), locked(),
              let key = try? P256.Signing.PublicKey(x963Representation: approved),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: raw),
              key.isValidSignature(signature, for: Data((AppName.original + "/MacUnlock/v1").utf8) + challenge.bytes) else {
            return .error(403, "Unlock authorization expired or invalid. Try Face ID again.")
        }
        if let problem = await perform() { return .error(409, problem) }
        return .json(["unlocked": true])
    }
}

struct PhoneUnlockRow: View {
    let phone: PairedPhone
    let phones: PairedPhones
    @ObservedObject var access: PhoneUnlock
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        if phone.unlockKey != nil {
            HStack {
                Label("Face ID can unlock this Mac", systemImage: "faceid")
                Spacer()
                Button("Remove Face ID", role: .destructive) {
                    access.clear(phone.id)
                    phones.setUnlockKey(nil, for: phone.id)
                }
            }
        } else if let offer = access.offers[phone.id] {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if offer.expires > access.now() {
                    VStack(alignment: .leading) {
                        Text("Allow this iPhone to unlock your Mac only if the code matches Jarvis.")
                        Text(offer.fingerprint).font(.headline.monospaced())
                        HStack {
                            Button("Allow Face ID") {
                                busy = true
                                Task {
                                    failed = !(await access.approve(offer, for: phone.id, phones: phones) {
                                        let context = LAContext()
                                        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Allow this iPhone to unlock your Mac with Face ID")) == true
                                    })
                                    busy = false
                                }
                            }.disabled(busy)
                            Button("Decline") { access.clear(phone.id) }
                        }
                        if failed { Text("Approval failed. Try again from your iPhone.") }
                    }
                }
            }
        }
    }
}
