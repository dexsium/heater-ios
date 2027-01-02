import Foundation
import CryptoKit

// Test-only substitutes for the application dependencies. The client itself
// is compiled directly from Heater/LocalFirmwareLAN.swift without changes.
struct SavedDevice { var isSecond = false; var cloudDeviceID: String?; var host = "192.168.1.1" }
enum CloudTokenStore { static func load(account: String) throws -> String? { nil } }
enum LANSession {
    static func account(_ id: String) -> String { id }
    static func bytes(_ hex: String) -> Data? {
        guard hex.count == 64 else { return nil }
        var result = Data(); var i = hex.startIndex
        for _ in 0..<32 {
            let j = hex.index(i, offsetBy: 2)
            guard let byte = UInt8(hex[i..<j], radix: 16) else { return nil }
            result.append(byte); i = j
        }
        return result
    }
}
enum DieselPilotAPI { static func allowedHost(_ host: String) -> Bool { true } }
enum CloudProvisioner {
    static func request(moduleHost: String, path: String, method: String, body: Data?, port: Int?) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }
}
struct LocalFirmwarePackage {
    struct Manifest: Codable { let target, version: String; let build, size: Int; let sha256, signature: String }
    let manifest: Manifest; let image: Data
    func validated() throws -> Self { self }
}
actor Mock {
    let id = "device-1234567890", token = String(repeating: "a", count: 64)
    let key = SymmetricKey(data: Data(repeating: 0x71, count: 32))
    var offset = 4096, operations: [String] = []
    func tag(_ s: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }
    func respond(_ path: String, _ body: Data) throws -> Data {
        precondition(body.count <= 8192)
        let json = try JSONSerialization.jsonObject(with: body) as! [String:String]
        if path.hasSuffix("challenge") {
            return try JSONSerialization.data(withJSONObject: ["id":id,"challenge":token,
                "proof":tag("ota-challenge|\(json["nonce"]!)|\(token)")])
        }
        let op=json["operation"]!, payload=json["payload"]!
        precondition(payload.utf8.count <= 6000)
        precondition(json["proof"] == tag("ota|\(token)|\(op)|\(payload)"))
        operations.append(op)
        if op == "chunk" {
            let item=try JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String:Any]
            precondition(item["offset"] as! Int == offset)
            offset += Data(base64Encoded: item["data"] as! String)!.count
        }
        let result="{\"offset\":\(offset),\"phase\":\(op == "finish" ? 2 : 1),\"build\":59,\"trial\":false}"
        return try JSONSerialization.data(withJSONObject: ["payload":result,"proof":tag("ota-reply|\(token)|\(result)")])
    }
}
@main struct Runner {
    @MainActor static func main() async throws {
        let mock=Mock(); let id=await mock.id; let key=await mock.key
        let client=LocalFirmwareLAN(id:id,key:key) { path,body in try await mock.respond(path,body) }
        let image=Data([0xe9])+Data(repeating:0xff,count:8199)
        let manifest=LocalFirmwarePackage.Manifest(target:"heater-esp32-4m-v1",version:"1.33.0",build:60,size:image.count,sha256:"test",signature:"test")
        var progress=0.0
        try await client.upload(LocalFirmwarePackage(manifest:manifest,image:image)) { progress=$0 }
        let operations=await mock.operations
        precondition(progress==1 && operations == ["start","chunk","chunk","finish"])
        print("Authenticated offline resume and worst-case chunk sizes passed")
    }
}
