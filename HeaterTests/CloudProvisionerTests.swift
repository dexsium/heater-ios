import XCTest
import CryptoKit
@testable import Heater

final class CloudProvisionerTests: XCTestCase {
    func testWiFiEnvelopeEncryptsCredentialsAndDeviceCanReadThem() throws {
        let device = P256.KeyAgreement.PrivateKey()
        let salt = Data(repeating: 3, count: 16)
        let session = CloudProvisioner.PairSession(publicKey: device.publicKey.x963Representation.base64EncodedString(),
                                                    sessionID: salt.base64EncodedString())
        let encrypted = try CloudProvisioner.wifiEnvelope(ssid: "Garage", password: "secret-password", deviceName: "DieselPilot", pairSession: session)
        XCTAssertFalse(String(decoding: encrypted, as: UTF8.self).contains("secret-password"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encrypted) as? [String: String])
        let nonce = try AES.GCM.Nonce(data: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["nonce"]))))
        let sealed = try AES.GCM.SealedBox(nonce: nonce,
            ciphertext: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["payload"]))),
            tag: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["tag"]))))
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["client_key"]))))
        let info = Data("heater-cloud-v2".utf8)
        let key = try device.sharedSecretFromKeyAgreement(with: peer)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
        let plain = try AES.GCM.open(sealed, using: key, authenticating: info)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: String])
        XCTAssertEqual(payload["ssid"], "Garage")
        XCTAssertEqual(payload["password"], "secret-password")
        XCTAssertThrowsError(try CloudProvisioner.wifiEnvelope(ssid: "", password: "x", deviceName: "DieselPilot", pairSession: session))
        XCTAssertThrowsError(try CloudProvisioner.wifiEnvelope(ssid: "Garage", password: String(repeating: "x", count: 65), deviceName: "DieselPilot", pairSession: session))
    }
    func testEnvelopeCanBeOpenedByDeviceKeyAgreement() throws {
        let registration = try JSONDecoder().decode(CloudDeviceRegistration.self,
            from: Data(#"{"device_id":"abcdefghijklmnop","device_key":"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ"}"#.utf8))
        let url = try XCTUnwrap(URL(string: "https://example.com:10443"))
        let device = P256.KeyAgreement.PrivateKey()
        let salt = Data(repeating: 7, count: 16)
        let session = CloudProvisioner.PairSession(publicKey: device.publicKey.x963Representation.base64EncodedString(),
                                                    sessionID: salt.base64EncodedString())
        let encrypted = try CloudProvisioner.envelope(serverURL: url, registration: registration, pairSession: session)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encrypted) as? [String: String])
        let nonce = try AES.GCM.Nonce(data: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["nonce"]))))
        let sealed = try AES.GCM.SealedBox(nonce: nonce,
            ciphertext: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["payload"]))),
            tag: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["tag"]))))
        let clientPublic = try P256.KeyAgreement.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["client_key"]))))
        let shared = try device.sharedSecretFromKeyAgreement(with: clientPublic)
        let info = Data("heater-cloud-v2".utf8)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
        let plaintext = try AES.GCM.open(sealed, using: key, authenticating: info)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual(decoded["host"] as? String, "example.com")
        XCTAssertEqual(decoded["port"] as? Int, 10443)
        XCTAssertEqual(decoded["device_key"] as? String, registration.deviceKey)
        XCTAssertFalse(String(decoding: encrypted, as: UTF8.self).contains(registration.deviceKey))
    }

    func testInvalidSessionIsRejected() throws {
        let registration = try JSONDecoder().decode(CloudDeviceRegistration.self,
            from: Data(#"{"device_id":"abcdefghijklmnop","device_key":"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ"}"#.utf8))
        XCTAssertThrowsError(try CloudProvisioner.envelope(serverURL: XCTUnwrap(URL(string: "https://example.com")),
                                                           registration: registration,
                                                           pairSession: .init(publicKey: "bad", sessionID: "bad")))
    }
}
