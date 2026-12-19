import XCTest
@testable import Heater

final class FirmwareTests: XCTestCase {
    func testRecoveryIsOfferedOnlyForAnUnconfirmedCommand() throws {
        let json = #"{"installed":{"version":"1.8.3","build":24},"latest":{"version":"1.8.4","build":25},"phase":"installed","reason":"busy","canInstall":false,"progress":0}"#
        var info = try JSONDecoder().decode(FirmwareInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.newer?.build, 25)
        XCTAssertNil(info.offer)
        XCTAssertTrue(info.waitingForReadiness)
        XCTAssertFalse(info.needsRecovery)
        info.commandPending = false
        XCTAssertFalse(info.needsRecovery)
        info.commandPending = true
        XCTAssertTrue(info.needsRecovery)
        XCTAssertTrue(info.message.contains("без повтора команды"))
        XCTAssertNil(info.offer)
        let waiting = FirmwareInfo(installed: info.installed, latest: info.latest, phase: "installed",
                                   reason: "unsafe", canInstall: false, progress: 0, commandPending: false)
        XCTAssertFalse(waiting.needsRecovery)
        XCTAssertTrue(waiting.waitingForReadiness)
        XCTAssertNil(waiting.offer)
        let ready = FirmwareInfo(installed: info.installed, latest: info.latest, phase: "installed",
                                 reason: nil, canInstall: true, progress: 0)
        XCTAssertFalse(ready.needsRecovery)
        XCTAssertFalse(ready.waitingForReadiness)
        XCTAssertEqual(ready.offer?.build, 25)
    }

    func testLiveInstallIsExplicitAndBoundToAnOffer() throws {
        let json = #"{"installed":{"version":"1.8.0","build":21},"latest":{"version":"1.8.1","build":22},"phase":"idle","canInstall":false,"canInstallRunning":true,"progress":0}"#
        let offer = try JSONDecoder().decode(FirmwareInfo.self, from: Data(json.utf8))
        XCTAssertEqual(offer.offer?.build, 22)
        XCTAssertTrue(offer.message.contains("без выключения"))
        let old = try JSONDecoder().decode(FirmwareInfo.self, from: Data(json.replacingOccurrences(of: "true", with: "false").utf8))
        XCTAssertNil(old.offer)
        XCTAssertTrue(FirmwareInfo.problem("stopped").contains("остановки"))
    }

    func testMeterNeverReportsFrequencyForAnIncompleteOrAmbiguousReading() throws {
        let json = #"{"phase":"done","khz":433920,"peak":-45,"floor":-101,"bursts":5}"#
        func reading(_ value: String) throws -> RemoteMeterReading {
            try JSONDecoder().decode(RemoteMeterReading.self, from: Data(value.utf8))
        }
        XCTAssertTrue(try XCTUnwrap(reading(json).frequency).contains("433,920"))
        for (old, new) in [("done", "ambiguous"), ("done", "listen"), ("433920", "433927"),
                           ("-45", "-97"), ("5}", "1}")] {
            XCTAssertNil(try reading(json.replacingOccurrences(of: old, with: new)).frequency)
        }
        XCTAssertNil(try reading(#"{"phase":"no_signal"}"#).frequency)
    }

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
