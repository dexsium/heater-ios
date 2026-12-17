import XCTest
@testable import Heater

final class CloudClientTests: XCTestCase {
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
    }
}
