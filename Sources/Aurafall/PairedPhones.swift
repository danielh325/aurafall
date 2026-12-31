import CryptoKit
import Foundation

struct PairedPhone: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let platform: String
    /// SHA-256 of the phone's token, which this Mac doesn't keep.
    let tokenHash: Data
    var lastUsed: Date
    /// What it spoke last; nil until it has said something, and for phones paired before there was a choice.
    var language: Language?
    /// The key it proves to be itself with when it comes by `DirectLink`; nil if it was paired through Tailscale.
    var device: String?
    var unlockKey: Data?
}

/// The phones that may control this Mac, and the code that lets one more in.
@MainActor
final class PairedPhones: ObservableObject {
    struct Code: Equatable { let text: String, expires: Date, wrongTries: Int }
    enum Outcome { case paired(token: String, PairedPhone), wrongCode, tooManyTries }

    static let codeLife: TimeInterval = 5 * 60
    static let maxTries = 5
    static let codeLength = 10
    private static let codeLetters = Array("abcdefghjkmnpqrstuvwxyz23456789")   // without those that look alike
    private static let key = "pairedPhones"
    private static let useNotedEvery: TimeInterval = 60

    @Published private(set) var all: [PairedPhone]
    @Published private(set) var code: Code?
    /// A code was guessed at too often. Nothing pairs until the user makes a new one.
    @Published private(set) var isBlocked = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
        do { all = try defaults.data(forKey: Self.key).map { try JSONDecoder().decode([PairedPhone].self, from: $0) } ?? [] } catch {
            NSLog("Aurafall phone: couldn't read the paired phones, so they have to pair again: \(error)")
            all = []
        }
    }

    func newCode(now: Date = Date()) {
        code = Code(text: String((0..<Self.codeLength).map { _ in Self.codeLetters.randomElement()! }), expires: now + Self.codeLife, wrongTries: 0)
        isBlocked = false
    }
    func endCode() { code = nil }

    func pair(code tried: String, name: String, platform: String, device: String? = nil, now: Date = Date()) -> Outcome {
        guard !isBlocked else { return .tooManyTries }
        guard let code, code.expires > now else { self.code = nil; return .wrongCode }
        guard Self.hash(tried) == Self.hash(code.text) else {   // as hashes, so the time it takes says nothing about the code
            self.code = Code(text: code.text, expires: code.expires, wrongTries: code.wrongTries + 1)
            guard code.wrongTries + 1 >= Self.maxTries else { return .wrongCode }
            (self.code, isBlocked) = (nil, true)
            return .tooManyTries
        }
        self.code = nil
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        let phone = PairedPhone(id: UUID(), name: Self.label(name, else: "Phone"), platform: Self.label(platform, else: ""), tokenHash: Self.hash(token), lastUsed: now, device: device)
        save(all.filter { device == nil || $0.device != device } + [phone])   // the same phone once more
        return .paired(token: token, phone)
    }

    func phone(withToken token: String) -> PairedPhone? {
        let hash = SHA256.hash(data: Data(token.utf8))
        return all.first { hash == $0.tokenHash }   // CryptoKit compares digests in constant time
    }

    func contains(_ id: UUID) -> Bool { all.contains { $0.id == id } }

    func noteUse(of id: UUID, now: Date = Date()) {
        guard let phone = all.first(where: { $0.id == id }), now.timeIntervalSince(phone.lastUsed) > Self.useNotedEvery else { return }
        save(all.map { var phone = $0; if phone.id == id { phone.lastUsed = now }; return phone })
    }

    func language(of id: UUID?) -> Language { all.first { $0.id == id }?.language ?? .en }
    func noteLanguage(_ language: Language, of id: UUID) {
        guard self.language(of: id) != language else { return }
        save(all.map { var phone = $0; if phone.id == id { phone.language = language }; return phone })
    }

    func setUnlockKey(_ key: Data?, for id: UUID) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var updated = all
        updated[index].unlockKey = key
        save(updated)
    }

    func remove(_ id: UUID) { save(all.filter { $0.id != id }) }

    private func save(_ phones: [PairedPhone]) {
        all = phones
        do { defaults.set(try JSONEncoder().encode(phones), forKey: Self.key) } catch { NSLog("Aurafall phone: couldn't save the paired phones: \(error)") }
    }

    private static func hash(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    /// A phone names itself, so only a short plain line is kept.
    private static func label(_ text: String, else fallback: String) -> String {
        let plain = text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(40)
        return plain.isEmpty ? fallback : String(plain)
    }
}
