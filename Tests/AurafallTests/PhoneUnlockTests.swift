import CryptoKit
import Foundation
import Testing
@testable import Aurafall

extension SharedAgentTests {
    @MainActor @Test func faceIDNeedsLocalApprovalAndFreshProof() async throws {
        let scene = try await PhoneScene(), service = scene.link.faceID, phones = scene.link.phones
        let saved = (service.ready, service.locked, service.now, service.perform)
        defer {
            (service.ready, service.locked, service.now, service.perform) = saved
            scene.end()
        }
        var locked = false, now = ContinuousClock.now, unlocks = 0
        service.ready = { true }
        service.locked = { locked }
        service.now = { now }
        service.perform = { unlocks += 1; return nil }
        let phone = try scene.pair(platform: "ios"), other = try scene.pair("Other", platform: "ios")
        let key = P256.Signing.PrivateKey(), wrong = P256.Signing.PrivateKey()
        func send(_ field: String, _ data: Data, as token: String? = phone.token) async throws -> Answer {
            try await scene.ask("POST", "/v1/unlock", token, [:], JSONEncoder().encode([field: data]))
        }
        let raw = key.publicKey.x963Representation
        func proof(_ signer: P256.Signing.PrivateKey = key) async throws -> Data {
            let reply = try await send("key", raw)
            let value = try #require(reply.json["challenge"] as? String)
            let nonce = try #require(Data(base64Encoded: value))
            #expect(nonce.count == 32)
            return try signer.signature(for: Data("Aurafall/MacUnlock/v1".utf8) + nonce).derRepresentation
        }
        #expect(try await send("key", raw, as: nil).status == 401)
        #expect(try await send("key", raw, as: scene.pair("Browser").token).status == 403)
        locked = true
        #expect(try await send("key", raw).status == 409)
        locked = false
        #expect(try await send("key", raw).json["approval"] as? Bool == true)
        let offer = try #require(service.offers[phone.id])
        #expect(!(await service.approve(offer, for: phone.id, phones: phones) { false }))
        now += .seconds(121)
        #expect(!(await service.approve(offer, for: phone.id, phones: phones) { true }))
        _ = try await send("key", raw)
        let fresh = try #require(service.offers[phone.id])
        #expect(await service.approve(fresh, for: phone.id, phones: phones) { true })
        #expect(try await send("key", raw).json["unlocked"] as? Bool == true)
        locked = true
        #expect(try await send("key", wrong.publicKey.x963Representation).status == 403)
        #expect(try await send("signature", proof(wrong)).status == 403)
        let old = try await proof()
        now += .seconds(21)
        #expect(try await send("signature", old).status == 403)
        let valid = try await proof()
        #expect(try await send("signature", valid, as: other.token).status == 403)
        #expect(unlocks == 0)
        #expect(try await send("signature", valid).status == 200)
        #expect(try await send("signature", valid).status == 403)
        let revoked = try await proof()
        phones.setUnlockKey(nil, for: phone.id)
        #expect(try await send("signature", revoked).status == 403)
        #expect(unlocks == 1)
    }
}
