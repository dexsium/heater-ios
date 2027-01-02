import Foundation
import CryptoKit

/// Authenticated local transfer. A successful transfer is not boot confirmation.
struct LocalFirmwareLAN {
    private struct Challenge: Decodable { let id, challenge, proof: String }
    private struct Reply: Decodable { let payload, proof: String }
    struct State: Decodable { let offset, phase, build: Int; let trial: Bool }
    typealias Transport = (String, Data) async throws -> Data
    private let id: String
    private let key: SymmetricKey
    private let post: Transport

    init(device: SavedDevice, host override: String? = nil) throws {
        let address = (override ?? device.host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !device.isSecond, let id = device.cloudDeviceID,
              let saved = try CloudTokenStore.load(account: LANSession.account(id)),
              let bytes = LANSession.bytes(saved), DieselPilotAPI.allowedHost(address) else {
            throw URLError(.userAuthenticationRequired)
        }
        self.id = id
        self.key = SymmetricKey(data: bytes)
        self.post = { path, body in
            try await CloudProvisioner.request(moduleHost: address, path: path, method: "POST", body: body, port: 8081)
        }
    }

    init(id: String, key: SymmetricKey, transport: @escaping Transport) {
        self.id = id
        self.key = key
        self.post = transport
    }

    private func tag(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }
    private func valid(_ proof: String, _ text: String) -> Bool {
        guard let bytes = LANSession.bytes(proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(bytes, authenticating: Data(text.utf8), using: key)
    }
    func request(_ operation: String, payload: String = "") async throws -> State {
        let nonce = UUID().uuidString
        let challengeBody = try JSONEncoder().encode(["nonce": nonce])
        let challengeData = try await post("/api/ota/challenge", challengeBody)
        let challenge = try JSONDecoder().decode(Challenge.self, from: challengeData)
        guard challenge.id == id, LANSession.bytes(challenge.challenge) != nil,
              valid(challenge.proof, "ota-challenge|\(nonce)|\(challenge.challenge)") else {
            throw URLError(.userAuthenticationRequired)
        }
        let message = "ota|\(challenge.challenge)|\(operation)|\(payload)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let body = try encoder.encode(["challenge": challenge.challenge, "operation": operation,
                                       "payload": payload, "proof": tag(message)])
        let replyData = try await post("/api/ota/request", body)
        let reply = try JSONDecoder().decode(Reply.self, from: replyData)
        guard valid(reply.proof, "ota-reply|\(challenge.challenge)|\(reply.payload)") else {
            throw URLError(.userAuthenticationRequired)
        }
        return try JSONDecoder().decode(State.self, from: Data(reply.payload.utf8))
    }

    @MainActor func upload(_ package: LocalFirmwarePackage, progress: @escaping (Double) -> Void) async throws {
        let package = try package.validated()
        let metadata = try JSONEncoder().encode(package.manifest)
        guard let manifest = String(data: metadata, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        let state = try await request("start", payload: manifest)
        var offset = state.offset
        guard offset >= 0, offset <= package.image.count,
              offset == package.image.count || offset % 4096 == 0 else { throw URLError(.cannotParseResponse) }
        while offset < package.image.count {
            try Task.checkCancellation()
            let end = min(offset + 4096, package.image.count)
            let chunk = package.image.subdata(in: offset..<end).base64EncodedString()
            let data = try JSONSerialization.data(withJSONObject: ["offset": offset, "data": chunk],
                                                  options: [.sortedKeys, .withoutEscapingSlashes])
            guard let payload = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
            let next = try await request("chunk", payload: payload)
            guard next.offset == end else { throw URLError(.cannotParseResponse) }
            offset = end
            progress(Double(offset) / Double(package.image.count))
        }
        let final = try await request("finish")
        guard final.offset == package.image.count, final.phase == 2 else { throw URLError(.cannotParseResponse) }
    }

    func activateAndConfirm(build: Int) async throws {
        _ = try await request("activate")
        let deadline = Date().addingTimeInterval(105)
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(2))
            guard let state = try? await request("status") else { continue }
            guard state.build == build else { continue }
            if !state.trial { return }
        }
        throw URLError(.timedOut)
    }
}
