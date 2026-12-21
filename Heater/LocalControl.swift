import Foundation
import CryptoKit

struct CommandRoute {
    let status: HeaterStatus
    var cloud: (CloudClient, String)? = nil
    var lan: LANSession? = nil
}

/// Use a scoped key delivered over the owner's TLS connection. No account
/// credentials, Wi-Fi secrets or device credentials travel over local HTTP.
struct LANSession {
    private struct Reply: Decodable {
        let id, challenge, payload, proof: String
    }
    let status: HeaterStatus
    private let host, challenge: String
    private let key: SymmetricKey
    static func account(_ id: String) -> String { "pending:lan-control:\(id)" }
    @MainActor private static var lastAttempt: [String: Date] = [:]
    @MainActor static func prepare(_ client: CloudClient, id: String) {
        guard Date().timeIntervalSince(lastAttempt[id] ?? .distantPast) > 60 else { return }
        lastAttempt[id] = Date()
        guard (try? CloudTokenStore.load(account: account(id))) == nil else { return }
        Task {
            if let key = try? await client.localAccess(deviceID: id), bytes(key) != nil {
                try? CloudTokenStore.save(key, account: account(id))
            }
        }
    }
    private static func bytes(_ hex: String) -> Data? {
        guard hex.utf8.count == 64, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let chars = Array(hex.utf8)
        return Data(stride(from: 0, to: 64, by: 2).compactMap {
            UInt8(String(decoding: chars[$0...($0+1)], as: UTF8.self), radix: 16)
        })
    }
    static func open(_ device: SavedDevice) async throws -> LANSession {
        guard !device.isSecond else { throw DeviceConnectionIssue.enrollment }
        let nonce = UUID().uuidString
        let body = try JSONEncoder().encode(["nonce": nonce])
        let data = try await CloudProvisioner.request(moduleHost: device.host, path: "/api/lan/read", method: "POST", body: body)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.id.count <= 128, !reply.id.isEmpty, bytes(reply.challenge) != nil,
              let proof = bytes(reply.proof) else { throw URLError(.cannotParseResponse) }
        let key: SymmetricKey
        if let id = device.cloudDeviceID {
            guard reply.id == id, let saved = try CloudTokenStore.load(account: account(id)),
                  let material = bytes(saved) else { throw URLError(.userAuthenticationRequired) }
            key = SymmetricKey(data: material)
        } else {
            guard let secret = try CloudTokenStore.load(account: FactoryReset.localAccount(reply.id)) else {
                throw URLError(.userAuthenticationRequired)
            }
            let root = SymmetricKey(data: SHA256.hash(data: Data(secret.utf8)))
            key = SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: Data("heater-lan-v1|\(reply.id)".utf8), using: root))
        }
        let message = "status|\(nonce)|\(reply.challenge)|\(reply.payload)"
        guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data(message.utf8), using: key) else {
            throw URLError(.userAuthenticationRequired)
        }
        let reading = try JSONDecoder().decode(HeaterStatus.self, from: Data(reply.payload.utf8))
        return LANSession(status: reading, host: device.host, challenge: reply.challenge, key: key)
    }
    func send(_ action: String, target: Bool, mode: String?, id: UUID) async throws {
        let op = action == "power" ? (target ? "on" : "off") : (action == "mode" ? (mode == "AUTO" ? "auto" : "manual") : action)
        let message = "command|\(challenge)|\(id.uuidString)|\(op)"
        let proof = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        let body = try JSONEncoder().encode(["id": id.uuidString, "challenge": challenge, "action": op, "proof": proof])
        _ = try await CloudProvisioner.request(moduleHost: host, path: "/api/lan/command", method: "POST", body: body)
    }
}
