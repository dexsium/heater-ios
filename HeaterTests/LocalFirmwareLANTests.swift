import XCTest
import CryptoKit
@testable import Heater

private actor LocalOTAMock {
    let id = "device-1234567890"
    let key = SymmetricKey(data: Data(repeating: 0x71, count: 32))
    let token = String(repeating: "a", count: 64)
    var offset = 4096
    var operations: [String] = []

    private func tag(_ value: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }
    func respond(_ path: String, _ body: Data) throws -> Data {
        XCTAssertLessThanOrEqual(body.count, 8192)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        if path.hasSuffix("challenge") {
            let nonce = try XCTUnwrap(json["nonce"])
            return try JSONSerialization.data(withJSONObject: ["id": id, "challenge": token,
                "proof": tag("ota-challenge|\(nonce)|\(token)")])
        }
        let op = try XCTUnwrap(json["operation"]), payload = try XCTUnwrap(json["payload"])
        XCTAssertLessThanOrEqual(payload.utf8.count, 6000)
        XCTAssertEqual(json["challenge"], token)
        XCTAssertEqual(json["proof"], tag("ota|\(token)|\(op)|\(payload)"))
        operations.append(op)
        if op == "chunk" {
            let part = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            XCTAssertEqual(part["offset"] as? Int, offset)
            let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(part["data"] as? String)))
            offset += bytes.count
        }
        let phase = op == "finish" ? 2 : 1
        let result = "{\"offset\":\(offset),\"phase\":\(phase),\"build\":59,\"trial\":false}"
        return try JSONSerialization.data(withJSONObject: ["payload": result, "proof": tag("ota-reply|\(token)|\(result)")])
    }
}

final class LocalFirmwareLANTests: XCTestCase {
    @MainActor func testResumedAuthenticatedTransfer() async throws {
        let mock = LocalOTAMock()
        let key = await mock.key, id = await mock.id
        let lan = LocalFirmwareLAN(id: id, key: key) { path, body in try await mock.respond(path, body) }
        let image = Data([0xe9]) + Data(repeating: 0xff, count: 8199)
        let hash = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let manifest = LocalFirmwarePackage.Manifest(target: "heater-esp32-4m-v1", version: "1.33.0",
            build: 60, size: image.count, sha256: hash, signature: "test")
        var progress = 0.0
        try await lan.upload(LocalFirmwarePackage(manifest: manifest, image: image)) { progress = $0 }
        XCTAssertEqual(progress, 1)
        let operations = await mock.operations
        XCTAssertEqual(operations, ["start", "chunk", "chunk", "finish"])
    }
}
