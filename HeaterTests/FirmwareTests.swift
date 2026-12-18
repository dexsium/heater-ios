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

    @MainActor func testJournalSurvivesTerminationAndAcknowledgement() throws {
        let suite = "firmware-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let release = FirmwareInfo.Release(version: "1.5.0", build: 6)
        var state = FirmwareInfo(installed: .init(version: "1.5.0", build: 5),
                                 latest: release, phase: "sending", reason: nil, canInstall: false,
                                 progress: 78, attempt: "a", target: release)
        FirmwareTracker(defaults: defaults).receive(state, for: id)
        let relaunched = FirmwareTracker(defaults: defaults)
        XCTAssertTrue(relaunched.pending(id))
        XCTAssertNil(relaunched.notice)
        state = FirmwareInfo(installed: release, latest: release, phase: "rebooting", reason: nil,
                             canInstall: false, progress: 100, attempt: "a", target: release)
        relaunched.receive(state, for: id)
        XCTAssertNil(relaunched.notice)
        let success = FirmwareInfo(installed: release, latest: release, phase: "installed", reason: "current",
                                   canInstall: false, progress: 0, attempt: "a", target: release)
        relaunched.receive(success, for: id)
        let confirmed = FirmwareTracker(defaults: defaults)
        let notice = try XCTUnwrap(confirmed.notice)
        XCTAssertEqual(notice.deviceID, id)
        XCTAssertEqual(notice.target, release)
        XCTAssertNil(notice.failure)
        confirmed.acknowledge(notice)
        let again = FirmwareTracker(defaults: defaults)
        again.receive(success, for: id)
        XCTAssertNil(again.notice)
        let failed = FirmwareInfo(installed: .init(version: "1.5.0", build: 5), latest: release,
                                  phase: "failed", reason: "offline", canInstall: false, progress: 0,
                                  attempt: "b", target: release, failure: "disconnected")
        again.receive(failed, for: id)
        XCTAssertEqual(again.notice?.failure, "disconnected")
        XCTAssertTrue(failed.message.contains("потерял связь"))
    }

    func testLegacyDeviceNeedsBootstrap() throws {
        let info = try JSONDecoder().decode(FirmwareInfo.self, from: Data(
            #"{"installed":null,"latest":null,"phase":"idle","reason":"usb","canInstall":false,"progress":0}"#.utf8))
        XCTAssertTrue(info.message.contains("USB"))
        XCTAssertNil(info.offer)
    }
}
