import XCTest
@testable import Heater

private final class RejectedAdjustment: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class CloudClientTests: XCTestCase {
    func testExplicitAdjustmentRejectionIsNotUncertainDelivery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RejectedAdjustment.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try CloudClient(baseURL: URL(string: "https://heater.example")!,
                                     ownerToken: String(repeating: "x", count: 48), session: session)
        do {
            _ = try await client.requestAdjustment(deviceID: "test", commandID: UUID(), action: "down")
            XCTFail("Unexpected success")
        } catch CloudClient.Failure.conflict { }
    }

    func testCloudMovePreservesEnrollmentAndLeavesOtherServersAlone() {
        let old = CloudDefaults.legacyAddress
        var devices = [SavedDevice(name: "Гараж", host: "192.0.2.1", cloudDeviceID: "one", cloudBaseURL: old, moduleID: "0123456789AB"),
                       SavedDevice(name: "Дом", host: "192.0.2.2", cloudDeviceID: "two", cloudBaseURL: old + "/"),
                       SavedDevice(name: "Локальный", host: "192.0.2.3"),
                       SavedDevice(name: "Другой", host: "192.0.2.4", cloudBaseURL: "https://custom.example")]
        let ids = devices.map(\.id)
        XCTAssertTrue(CloudDefaults.migrateDevices(&devices))
        XCTAssertEqual(devices.map(\.id), ids)
        XCTAssertEqual(devices[0].cloudDeviceID, "one")
        XCTAssertEqual(devices[0].moduleID, "0123456789AB")
        XCTAssertEqual(devices[0].cloudBaseURL, CloudDefaults.address)
        XCTAssertEqual(devices[1].cloudBaseURL, CloudDefaults.address)
        XCTAssertNil(devices[2].cloudBaseURL)
        XCTAssertEqual(devices[3].cloudBaseURL, "https://custom.example")
        XCTAssertFalse(CloudDefaults.migrateDevices(&devices))
        XCTAssertEqual(CloudDefaults.migrated(old + "/other"), old + "/other")
        XCTAssertEqual(CloudDefaults.migrated(CloudDefaults.retiredRussianAddress), CloudDefaults.address)
        XCTAssertEqual(CloudDefaults.migrated(CloudDefaults.retiredRussianAddress + "/"), CloudDefaults.address)
        XCTAssertEqual(CloudDefaults.migrated(CloudDefaults.previousHeaterAddress), CloudDefaults.address)
        XCTAssertEqual(CloudDefaults.migrated(CloudDefaults.previousHeaterAddress + "/"), CloudDefaults.address)
        XCTAssertEqual(CloudDefaults.address, "https://heater.bscheker.ru")
    }

    func testRejectsUnencryptedAndCredentialURLs() throws {
        let token = String(repeating: "a", count: 43)
        for value in ["http://example.com", "https://user@example.com", "https://example.com/path", "https://example.com/?token=x"] {
            XCTAssertThrowsError(try CloudClient(baseURL: XCTUnwrap(URL(string: value)), ownerToken: token))
        }
        XCTAssertNoThrow(try CloudClient(baseURL: XCTUnwrap(URL(string: "https://example.com")), ownerToken: token))
    }

    func testRejectsWeakTokens() throws {
        XCTAssertThrowsError(try CloudClient(baseURL: XCTUnwrap(URL(string: "https://example.com")), ownerToken: "short"))
    }

    func testDecodesServerResponse() throws {
        let registration = try JSONDecoder().decode(CloudDeviceRegistration.self,
            from: Data(#"{"device_id":"device","device_key":"secret"}"#.utf8))
        XCTAssertEqual(registration.deviceID, "device")
        XCTAssertEqual(registration.deviceKey, "secret")
        let status = try JSONDecoder().decode(CloudDeviceStatus.self, from: Data(#"{"online":true,"state":null}"#.utf8))
        XCTAssertTrue(status.online)
        XCTAssertNil(status.state)
        let malformed = try JSONDecoder().decode(CloudDeviceStatus.self, from: Data(#"{"online":true,"state":"RUNNING","case":"invalid"}"#.utf8))
        XCTAssertNil(malformed.caseTemperature)
    }

    func testPendingRegistrationSurvivesReloadAndCanBeRemoved() throws {
        let address = "https://test-\(UUID().uuidString).example"
        let moduleID = "012345ABCDEF"
        let registration = try JSONDecoder().decode(CloudDeviceRegistration.self,
            from: Data(#"{"device_id":"device","device_key":"secret"}"#.utf8))
        defer { try? PendingCloudRegistrationStore.remove(address: address, moduleID: moduleID) }
        do { try PendingCloudRegistrationStore.save(registration, address: address, moduleID: moduleID) }
        catch let error as NSError {
            #if targetEnvironment(simulator)
            if error.domain == NSOSStatusErrorDomain && error.code == -34018 {
                throw XCTSkip("Симулятор без подписанного entitlement связки ключей; проверка требуется на подписанном приложении.")
            }
            #endif
            throw error
        }
        let loaded = try XCTUnwrap(PendingCloudRegistrationStore.load(address: address, moduleID: moduleID))
        XCTAssertEqual(loaded.deviceID, registration.deviceID)
        XCTAssertEqual(loaded.deviceKey, registration.deviceKey)
        XCTAssertNil(try PendingCloudRegistrationStore.load(address: address, moduleID: "012345ABCDE0"))
        try PendingCloudRegistrationStore.remove(address: address, moduleID: moduleID)
        XCTAssertNil(try PendingCloudRegistrationStore.load(address: address, moduleID: moduleID))
    }

    func testGeneratedDeviceCredentialsAreDistinctAndURLSafe() throws {
        let first = try CloudDeviceRegistration.generate()
        let second = try CloudDeviceRegistration.generate()
        XCTAssertNotEqual(first.deviceID, second.deviceID)
        XCTAssertNotEqual(first.deviceKey, second.deviceKey)
        XCTAssertEqual(first.deviceKey.count, 43)
        XCTAssertTrue(first.deviceKey.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
    }

    func testRestoredDeviceSummaryDecodesWithoutLocalAddress() throws {
        let value = try JSONDecoder().decode(CloudDeviceSummary.self,
            from: Data(#"{"device_id":"device_0123456789","module_id":"AABBCC112233"}"#.utf8))
        XCTAssertEqual(value.deviceID, "device_0123456789")
        XCTAssertEqual(value.moduleID, "AABBCC112233")
    }
}
