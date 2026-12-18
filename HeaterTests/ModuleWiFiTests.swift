import XCTest
@testable import Heater

final class ModuleWiFiTests: XCTestCase {
    private func info(_ json: String) throws -> ModuleInfo {
        try JSONDecoder().decode(ModuleInfo.self, from: Data(json.utf8))
    }

    func testVisibleNetworksPreserveNamesAndFilterDuplicates() throws {
        let response = try JSONDecoder().decode(WiFiScanResponse.self,
            from: Data(#"{"networks":["","Diesel-Pilot","Гараж","Гараж"," G ","Garage","garage"]}"#.utf8))
        XCTAssertEqual(response.visible, ["Гараж", " G ", "Garage", "garage"])
    }

    func testAcceptDoesNotProveStationConnection() throws {
        try CloudProvisioner.checkWiFiAcknowledgement(Data(#"{"accepted":true}"#.utf8))
        try CloudProvisioner.checkWiFiAcknowledgement(Data(#"{"configured":true}"#.utf8))
        XCTAssertThrowsError(try CloudProvisioner.checkWiFiAcknowledgement(Data(#"{"configured":false}"#.utf8)))
        XCTAssertThrowsError(try CloudProvisioner.checkWiFiAcknowledgement(Data("OK".utf8)))
        for state in ["connecting", "joined", "idle"] {
            let ap = try info(#"{"wifiMode":"AP","wifiState":"\#(state)","homeIP":"192.168.1.25"}"#)
            XCTAssertNotNil(ap.connectionProblem(expectedID: nil, ssid: "Garage"))
        }
    }

    func testStationChecksIdentityAndNetworkBeforeSaving() throws {
        let station = try info(#"{"moduleID":"AABB1234ABCD","wifiMode":"STA","wifiSSID":"Garage","version":"1.3.1","firmwareBuild":2}"#)
        XCTAssertNil(station.connectionProblem(expectedID: "AABB1234ABCD", ssid: "Garage"))
        XCTAssertNotNil(station.connectionProblem(expectedID: "other", ssid: "Garage"))
        XCTAssertNotNil(station.connectionProblem(expectedID: "AABB1234ABCD", ssid: "garage"))
        XCTAssertEqual(station.firmwareDescription, "1.3.1 (сборка 2)")
        XCTAssertEqual(ModuleWiFi.bonjourName(station.moduleID), "dieselpilot-1234abcd.local")
        XCTAssertNil(ModuleWiFi.bonjourName("not-an-id"))
        let legacy = try info(#"{"wifiMode":"STA","version":"1.3"}"#)
        XCTAssertEqual(legacy.firmwareDescription, "1.3")
        XCTAssertNil(legacy.connectionProblem(expectedID: nil, ssid: "Garage"))
    }

    func testFailureEvenIfModuleReconnectedToPriorNetwork() throws {
        var messages = Set<String>()
        for failure in ["auth", "no_ap", "association", "timeout", "storage"] {
            let old = try info(#"{"wifiMode":"STA","wifiState":"failed","wifiError":"\#(failure)"}"#)
            messages.insert(try XCTUnwrap(old.connectionProblem(expectedID: nil, ssid: "Garage")))
        }
        XCTAssertEqual(messages.count, 5)
    }
}
