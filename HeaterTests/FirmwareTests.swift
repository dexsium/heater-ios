import XCTest
@testable import Heater

final class FirmwareTests: XCTestCase {
    func testOfferRequiresNewerBuildAndExplicitReadiness() throws {
        let json = #"{"installed":{"version":"1.5.0","build":4},"latest":{"version":"1.5.0","build":5},"phase":"idle","reason":null,"canInstall":true,"progress":0}"#
        func decode(_ source: String) throws -> FirmwareInfo {
            try JSONDecoder().decode(FirmwareInfo.self, from: Data(source.utf8))
        }
        XCTAssertEqual(try decode(json).offer?.label, "1.5.0 (сборка 5)")
        for (old, new) in [("true", "false"), ("null", "\"offline\""), ("idle", "sending"),
                           ("idle", "rebooting"), ("idle", "unknown"), (":5}", ":4}"), (":5}", ":3}")] {
            XCTAssertNil(try decode(json.replacingOccurrences(of: old, with: new)).offer)
        }
    }

    func testLegacyDeviceNeedsBootstrap() throws {
        let info = try JSONDecoder().decode(FirmwareInfo.self, from: Data(
            #"{"installed":null,"latest":null,"phase":"idle","reason":"usb","canInstall":false,"progress":0}"#.utf8))
        XCTAssertTrue(info.message.contains("USB"))
        XCTAssertNil(info.offer)
    }
}
