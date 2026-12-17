import Foundation
import CryptoKit

enum CloudProvisioner {
    enum Failure: Error { case invalidSession, invalidServer, invalidModule, response }

    struct PairSession: Decodable {
        let publicKey: String
        let sessionID: String
        enum CodingKeys: String, CodingKey { case publicKey = "public_key", sessionID = "session_id" }
    }
    private struct ModuleCloudInfo: Decodable {
        let deviceID: String?
        enum CodingKeys: String, CodingKey { case deviceID = "device_id" }
    }

    static func start(moduleHost: String) async throws -> PairSession {
        let data = try await request(moduleHost: moduleHost, path: "/api/cloud/start", method: "POST", body: Data())
        return try JSONDecoder().decode(PairSession.self, from: data)
    }

    static func configure(moduleHost: String, serverURL: URL, registration: CloudDeviceRegistration,
                          pairSession: PairSession) async throws {
        let body = try envelope(serverURL: serverURL, registration: registration, pairSession: pairSession)
        _ = try await request(moduleHost: moduleHost, path: "/api/cloud/setup", method: "POST", body: body)
    }

    static func configuredDeviceID(moduleHost: String) async throws -> String? {
        let data = try await request(moduleHost: moduleHost, path: "/api/cloud/info", method: "GET", body: nil)
        return try JSONDecoder().decode(ModuleCloudInfo.self, from: data).deviceID
    }

    static func envelope(serverURL: URL, registration: CloudDeviceRegistration, pairSession: PairSession) throws -> Data {
        guard let components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", let host = components.host,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/",
              (1...65535).contains(components.port ?? 443) else { throw Failure.invalidServer }
        guard let publicData = Data(base64Encoded: pairSession.publicKey), publicData.count == 65,
              let salt = Data(base64Encoded: pairSession.sessionID), salt.count == 16 else { throw Failure.invalidSession }
        let devicePublic = try P256.KeyAgreement.PublicKey(x963Representation: publicData)
        let clientPrivate = P256.KeyAgreement.PrivateKey()
        let shared = try clientPrivate.sharedSecretFromKeyAgreement(with: devicePublic)
        let info = Data("heater-cloud-v2".utf8)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
        let plaintext = try JSONSerialization.data(withJSONObject: ["host": host, "port": components.port ?? 443,
            "device_id": registration.deviceID, "device_key": registration.deviceKey])
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: info)
        return try JSONSerialization.data(withJSONObject: ["nonce": Data(sealed.nonce).base64EncodedString(),
            "payload": sealed.ciphertext.base64EncodedString(), "tag": sealed.tag.base64EncodedString(),
            "client_key": clientPrivate.publicKey.x963Representation.base64EncodedString(), "session_id": pairSession.sessionID])
    }

    private static func request(moduleHost: String, path: String, method: String, body: Data?) async throws -> Data {
        let host = moduleHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DieselPilotAPI.allowedHost(host) else { throw Failure.invalidModule }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.path = path
        guard let url = components.url else { throw Failure.invalidModule }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: ProvisionNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode), data.count < 4096 else {
            throw Failure.response
        }
        return data
    }
}

private final class ProvisionNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
