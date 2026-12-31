import CryptoKit
import LocalAuthentication
import SwiftUI

struct FaceUnlockButton: View {
    @Environment(Phone.self) private var phone
    @State private var busy = false
    @State private var result: String?

    var body: some View {
        Button("Unlock Mac with Face ID", systemImage: "faceid") {
            guard !busy, let mac = phone.mac else { return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    result = try await unlock(mac)
                } catch let refusal as Refused {
                    result = refusal.status == 404 ? String(localized: "Update Aurafall on your Mac first.") : refusal.message
                } catch let error as LAError {
                    if ![.userCancel, .appCancel, .systemCancel].contains(error.code) { result = error.localizedDescription }
                } catch {
                    result = error.localizedDescription
                }
            }
        }
        .disabled(busy || !phone.ui.isConnected)
        .alert("Unlock Mac", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK") { result = nil }
        } message: { Text(result ?? "") }
    }

    private func unlock(_ mac: Mac) async throws -> String {
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              context.biometryType == .faceID, SecureEnclave.isAvailable else {
            return String(localized: "Enable Face ID on this iPhone and allow Jarvis to use it.")
        }
        let reason = String(localized: "Unlock your paired Mac")
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason),
              phone.mac === mac, var paired = Vault.load(), mac.belongs(to: paired) else { throw CancellationError() }

        typealias Key = SecureEnclave.P256.Signing.PrivateKey
        let key: Key
        if let wrapped = paired.wrappedUnlockKey {
            key = try Key(dataRepresentation: wrapped, authenticationContext: context)
        } else {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                    [.privateKeyUsage, .biometryCurrentSet], nil) else { throw URLError(.userAuthenticationRequired) }
            key = try Key(accessControl: access, authenticationContext: context)
            paired.wrappedUnlockKey = key.dataRepresentation
            guard Vault.update(paired) else { return String(localized: "Couldn’t store the Face ID key.") }
        }
        let publicKey = key.publicKey.x963Representation
        let answer = try await mac.faceUnlock("key", publicKey)
        if answer.approval == true {
            let code = SHA256.hash(data: publicKey).prefix(6).map { String(format: "%02X", $0) }.joined()
            return String(localized: "On your Mac, open Aurafall → Settings → Phone. Within two minutes, allow Face ID only if this code matches:\n\n\(code)")
        }
        if answer.unlocked == true { return String(localized: "Your Mac is already unlocked.") }
        guard let nonce = answer.challenge, nonce.count == 32, phone.mac === mac,
              UIApplication.shared.applicationState != .background else { throw URLError(.badServerResponse) }
        let signature = try key.signature(for: Data("Aurafall/MacUnlock/v1".utf8) + nonce)
        guard phone.mac === mac, UIApplication.shared.applicationState != .background,
              try await mac.faceUnlock("signature", signature.derRepresentation).unlocked == true else {
            throw URLError(.badServerResponse)
        }
        return String(localized: "Mac unlocked.")
    }
}
