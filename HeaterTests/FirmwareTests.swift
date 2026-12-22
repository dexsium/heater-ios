import XCTest
@testable import Heater

final class FirmwareTests: XCTestCase {
    private func estimateReadings(_ overrides: [String: Any] = [:]) throws -> [HeaterStatus] {
        var fields: [String: Any] = [
            "online": true, "version": "V1", "state": "RUNNING", "mode": "MANUAL",
            "errorName": "NORMAL", "v1Page": 44, "radioValid": true, "radioAgeMs": 12,
            "powerLevel": 3, "v1AgeMs": ["control": 20], "v1Estimate": [3, 310, 3100, 100]
        ]
        fields.merge(overrides) { _, value in value }
        let data = try JSONSerialization.data(withJSONObject: fields)
        let local = try JSONDecoder().decode(HeaterStatus.self, from: data)
        let cloud = try JSONDecoder().decode(CloudDeviceStatus.self, from: data).onlineReading()
        return [local, cloud]
    }

    func testV1EstimatesRoundTripAndCannotEnableCommands() throws {
        for reading in try estimateReadings() {
            let panel = HeaterIndicators(reading)
            XCTAssertEqual(panel.pump, .estimated("3,10 Гц"))
            XCTAssertEqual(panel.fan, .estimated("3100 об/мин"))
            XCTAssertEqual(panel.pump.componentValue, "≈3,10 Гц")
            XCTAssertEqual(panel.fan.componentValue, "≈3100 об/мин")
            XCTAssertTrue(panel.pump.active && panel.fan.active)
            XCTAssertTrue(panel.pump.spokenValue.contains("по звуку"))
            XCTAssertTrue(panel.explanation?.contains("звука") == true)
            XCTAssertNil(reading.adjustment)
            XCTAssertNil(reading.pumpFrequencyText)
            XCTAssertNil(reading.pulses)
            XCTAssertNotNil(reading.estimatedComponents(after: 29.89))
            XCTAssertNil(reading.estimatedComponents(after: 29.9))
        }
        for values in [[1, 140, 2300, 0], [1, 200, 2450, 10], [6, 440, 4000, 0]] {
            for reading in try estimateReadings(["powerLevel": values[0], "v1Estimate": values, "v1Control": true]) {
                XCTAssertTrue(HeaterIndicators(reading).pump.isEstimate)
                XCTAssertEqual(reading.adjustment, Double(values[0]))
            }
        }
    }

    func testEachFreshSensorOverridesOnlyItsOwnEstimate() throws {
        for reading in try estimateReadings(["pulses": ["pump": [250, 10], "fan": [3200, 5000]]]) {
            let panel = HeaterIndicators(reading)
            XCTAssertEqual(panel.pump, .measured("2,50 Гц"))
            XCTAssertEqual(panel.fan, .estimated("3100 об/мин"))
            XCTAssertTrue(panel.explanation?.contains("датчика") == true)
        }
        for reading in try estimateReadings(["pulses": ["pump": [250, 7000], "fan": [3200, 10]]]) {
            let panel = HeaterIndicators(reading)
            XCTAssertEqual(panel.pump, .estimated("3,10 Гц"))
            XCTAssertEqual(panel.fan, .measured("3200 об/мин"))
        }
        for reading in try estimateReadings(["pulses": ["pump": [250, 10], "fan": [3200, 10]]]) {
            let panel = HeaterIndicators(reading)
            XCTAssertEqual(panel.pump, .measured("2,50 Гц"))
            XCTAssertEqual(panel.fan, .measured("3200 об/мин"))
            XCTAssertFalse(panel.explanation?.contains("звука") == true)
        }
    }

    func testV1EstimatesRequireFreshMatchingManualState() throws {
        let invalid: [[String: Any]] = [
            ["version": "V2"], ["state": "OFF"], ["state": "STARTUP"], ["state": "COOLING"],
            ["mode": "AUTO"], ["errorName": "MOTOR"], ["errorName": NSNull()],
            ["radioValid": false], ["radioAgeMs": 30000], ["v1AgeMs": ["control": 30000]],
            ["radio": ["chip": "ready", "paired": false, "searching": false]],
            ["radio": ["chip": "ready", "paired": true, "searching": true]],
            ["v1Page": 42], ["powerLevel": 2], ["powerLevel": NSNull()]
        ]
        for fields in invalid {
            for reading in try estimateReadings(fields) {
                let panel = HeaterIndicators(reading)
                XCTAssertFalse(panel.pump.isEstimate || panel.fan.isEstimate, "\(fields)")
            }
        }
        for fields in [["radioAgeMs": 29950] as [String: Any], ["v1AgeMs": ["control": 29950]]] {
            for reading in try estimateReadings(fields) {
                XCTAssertNil(reading.estimatedComponents(after: 0.1))
            }
        }
        XCTAssertNil(HeaterIndicators(nil).fan.componentValue)
    }

    func testMissingOrMalformedEstimatePreservesV1ModeIndicators() throws {
        let invalid: [Any] = [NSNull(), true, "3", [3, 310, 3100], [3, 310, 3100, 0, 1],
                              [3, 139, 3100, 0], [3, 441, 3100, 0], [3, 310, 2299, 0],
                              [3, 310, 4001, 0], [3, 310, 3100, -1], [3, 310, 3100, 30000]]
        for values in invalid {
            for reading in try estimateReadings(["v1Estimate": values]) {
                let panel = HeaterIndicators(reading)
                XCTAssertEqual(panel.pump, .fuel)
                XCTAssertEqual(panel.fan, .running)
                XCTAssertNil(panel.pump.componentValue)
                XCTAssertNil(panel.fan.componentValue)
            }
        }
    }

    func testControllerArchiveProgressAndFailures() throws {
        let data = Data(#"{"online":true,"shtQueue":[24,0,1]}"#.utf8)
        let remote = try JSONDecoder().decode(CloudDeviceStatus.self, from: data).onlineReading()
        XCTAssertEqual(remote.archiveStatus?.blocks, 24)
        XCTAssertNil(SHTArchiveStatus([0,0,1])?.note)
        XCTAssertNotNil(SHTArchiveStatus([0,1,0])?.note)
        XCTAssertNil(SHTArchiveStatus([1201,0,1]))
        XCTAssertNil(SHTArchiveStatus([1]))
    }

    func testPulseReadingsRemainIndependentFromV1AndExpire() throws {
        let payload = #"{"online":true,"version":"V1","radioValid":true,"radioAgeMs":10,"state":"RUNNING","v1Page":44,"mode":"MANUAL","powerLevel":4,"pulses":{"pump":[250,100],"fan":[3000,20]}}"#
        let data = Data(payload.utf8)
        let local = try JSONDecoder().decode(HeaterStatus.self, from: data)
        let cloud = try JSONDecoder().decode(CloudDeviceStatus.self, from: data).onlineReading()
        for status in [local, cloud] {
            let panel = HeaterIndicators(status)
            XCTAssertEqual(panel.pump, .measured("2,50 Гц"))
            XCTAssertEqual(panel.fan, .measured("3000 об/мин"))
            XCTAssertNil(status.pumpFrequencyText)
            XCTAssertEqual(status.powerLevel, 4)
            XCTAssertNil(status.pulses?.pumpText(after: 6.9))
            XCTAssertNil(status.pulses?.fanText(after: 4.98))
        }
        let invalid = ComponentPulses(pump: [0,0], fan: [1234,-1])
        XCTAssertNil(invalid.pumpText(after: 0))
        XCTAssertNil(invalid.fanText(after: 0))
        let stale = payload.replacingOccurrences(of: "250,100", with: "250,7000")
            .replacingOccurrences(of: "3000,20", with: "3000,5000")
        let indicators = HeaterIndicators(try JSONDecoder().decode(HeaterStatus.self, from: Data(stale.utf8)))
        XCTAssertEqual(indicators.pump, .fuel)
        XCTAssertEqual(indicators.fan, .running)
    }

    func testStagedDownloadNeedsExplicitPermissionAndCannotTurnIntoInstall() throws {
        let json = #"{"installed":{"version":"1.20.0","build":47},"latest":{"version":"1.21.0","build":48},"phase":"idle","canInstall":false,"canDownload":true,"stagedOTA":true,"reason":"unsafe","detail":"radio_stale","progress":0}"#
        var state = try JSONDecoder().decode(FirmwareInfo.self, from: Data(json.utf8))
        let download = try XCTUnwrap(state.proposal)
        XCTAssertTrue(download.downloadOnly)
        XCTAssertFalse(download.live)
        XCTAssertNil(state.offer)
        state.commandPending = true
        XCTAssertNil(state.proposal)
        state.commandPending = false
        state.stagedOTA = nil
        XCTAssertNil(state.proposal)
        let ready = FirmwareInfo(installed: state.installed, latest: state.latest, phase: "downloaded",
                                 reason: nil, canInstall: true, progress: 0, stagedOTA: true, downloaded: true)
        let install = try XCTUnwrap(ready.proposal)
        XCTAssertNotEqual(download, install)
        XCTAssertTrue(install.fromStorage)
        XCTAssertFalse(install.downloadOnly)
        XCTAssertFalse(ready.confirmedInstallation)
        var lost = ready
        lost.downloaded = false
        XCTAssertNotEqual(lost.proposal, install)
        XCTAssertFalse(lost.savedOnController)
    }

    @MainActor func testSavedImageEndsWatchWithoutAnnouncingInstallation() throws {
        let suite = "firmware-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let current = FirmwareInfo.Release(version: "1.20.0", build: 47)
        let next = FirmwareInfo.Release(version: "1.21.0", build: 48)
        var sending = FirmwareInfo(installed: current, latest: next, phase: "sending", reason: nil,
                                   canInstall: false, progress: 100, attempt: "transfer", target: next,
                                   runningTransfer: true, stagedOTA: true, awaitingActivation: true)
        XCTAssertTrue(sending.allowsStop)
        XCTAssertTrue(sending.message.contains("30 секунд"))
        FirmwareTracker(defaults: defaults).receive(sending, for: id)
        sending.stagedOTA = nil
        XCTAssertFalse(sending.allowsStop)
        let tracker = FirmwareTracker(defaults: defaults)
        XCTAssertTrue(tracker.pending(id))
        let done = FirmwareInfo(installed: current, latest: next, phase: "downloaded", reason: "unsafe",
                                canInstall: false, progress: 0, attempt: "transfer", target: next,
                                detail: "radio_stale", stagedOTA: true, downloaded: true)
        tracker.receive(done, for: id)
        XCTAssertNil(tracker.notice)
        XCTAssertFalse(tracker.pending(id))
        XCTAssertFalse(FirmwareTracker(defaults: defaults).pending(id))
        XCTAssertTrue(done.savedOnController)
        XCTAssertNil(done.proposal)
        XCTAssertFalse(done.allowsStop)
    }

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

    func testPreviousFailureIsVisibleWhenUpdateIsOfferedAgain() {
        let info = FirmwareInfo(installed: .init(version: "1.13.0", build: 33),
                                latest: .init(version: "1.14.0", build: 34), phase: "failed",
                                reason: nil, canInstall: false, progress: 0, failure: "unsafe",
                                canInstallRunning: true)
        XCTAssertEqual(info.offer?.build, 34)
        XCTAssertEqual(info.previousFailure, FirmwareInfo.problem("unsafe"))
        XCTAssertTrue(info.message.contains("без выключения"))
        XCTAssertFalse(info.confirmedInstallation)
    }

    func testReadinessDetailsDistinguishConnectionAndCommandConflicts() throws {
        let raw = #"{"installed":null,"latest":{"version":"1.16.0","build":36},"phase":"idle","reason":"offline","detail":"report_stale","commandPending":false,"canInstall":false,"progress":0}"#
        let offline = try JSONDecoder().decode(FirmwareInfo.self, from: Data(raw.utf8))
        XCTAssertTrue(offline.waitingForReadiness)
        XCTAssertTrue(offline.message.contains("свежих данных"))
        XCTAssertFalse(offline.needsRecovery)
        XCTAssertNil(offline.offer)
        var busy = FirmwareInfo(installed: .init(version: "1.15.0", build: 35), latest: offline.latest,
                                phase: "idle", reason: "busy", canInstall: false, progress: 0,
                                commandPending: true, detail: "command")
        XCTAssertTrue(busy.needsRecovery)
        for (cause, phrase) in [("recording", "V1"), ("reset", "сброс"), ("transitional", "продувки"),
                                 ("radio_stale", "радио"), ("heater_error", "ошибке"), ("module_busy", "занят")] {
            busy.detail = cause
            XCTAssertTrue(busy.message.contains(phrase))
            XCTAssertTrue(busy.waitingForReadiness)
            XCTAssertFalse(busy.needsRecovery)
            XCTAssertNil(busy.offer)
        }
    }

    func testWaitingForV1PageDoesNotReplaceLivePermission() {
        var info = FirmwareInfo(installed: .init(version: "1.14.0", build: 34),
                                latest: .init(version: "1.16.0", build: 36),
                                phase: "failed", reason: nil, canInstall: false, progress: 0,
                                failure: "mode_changed", canInstallRunning: true,
                                commandPending: false, detail: "awaiting_main")
        XCTAssertEqual(info.offer?.build, 36)
        XCTAssertTrue(info.message.contains("16 секунд"))
        for cause in ["radio_stale", "mode_changed", "heater_error", "module_busy"] {
            info.failure = cause
            XCTAssertNotEqual(info.previousFailure, FirmwareInfo.problem("unknown"))
            XCTAssertNotEqual(info.message, info.previousFailure)
        }
        info.commandPending = true
        XCTAssertNil(info.offer)
        info.commandPending = false
        info.canInstallRunning = false
        XCTAssertNil(info.offer)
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
        XCTAssertTrue(failed.previousFailure?.contains("потерял связь") == true)
        XCTAssertTrue(failed.waitingForReadiness)
        XCTAssertTrue(failed.message.contains("Сервер пока"))
    }

    @MainActor func testRestartSurvivesRelaunchAndRequiresConfirmedBuild() throws {
        let suite = "restart-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID(), start = Date(timeIntervalSince1970: 12345)
        let old = FirmwareInfo.Release(version: "1.8.6", build: 27)
        let next = FirmwareInfo.Release(version: "1.9.0", build: 28)
        func sample(_ phase: String, _ current: FirmwareInfo.Release, _ attempt: String = "test") -> FirmwareInfo {
            FirmwareInfo(installed: current, latest: next, phase: phase, reason: nil,
                         canInstall: false, progress: 100, attempt: attempt, target: next)
        }
        let tracker = FirmwareTracker(defaults: defaults)
        XCTAssertLessThan(sample("sending", old).transferPercent, 100)
        tracker.receive(sample("rebooting", old), for: id, now: start)
        let waiting = try XCTUnwrap(tracker.restart(id))
        XCTAssertNil(waiting.online)
        XCTAssertGreaterThan(waiting.estimate(at: start.addingTimeInterval(6)), waiting.estimate(at: start))
        XCTAssertLessThan(waiting.estimate(at: start.addingTimeInterval(155)), 60)
        let reopened = FirmwareTracker(defaults: defaults)
        XCTAssertEqual(reopened.restart(id), waiting)
        let connected = start.addingTimeInterval(7)
        reopened.receive(sample("rebooting", next), for: id, now: connected)
        reopened.receive(sample("rebooting", next), for: id, now: start.addingTimeInterval(10))
        let resumed = FirmwareTracker(defaults: defaults)
        let checking = try XCTUnwrap(resumed.restart(id))
        XCTAssertEqual(checking.began, start)
        XCTAssertEqual(checking.online, connected)
        XCTAssertEqual(checking.seconds(at: start.addingTimeInterval(10)), 10)
        XCTAssertEqual(checking.seconds(at: start.addingTimeInterval(-10)), 0)
        XCTAssertEqual(checking.estimate(at: connected), 60)
        XCTAssertGreaterThan(checking.estimate(at: connected.addingTimeInterval(8)), 60)
        XCTAssertLessThan(checking.estimate(at: connected.addingTimeInterval(3600)), 100)
        XCTAssertNil(resumed.notice)
        resumed.receive(sample("installed", next, "previous"), for: id, now: connected)
        resumed.receive(sample("installed", old), for: id, now: connected)
        XCTAssertNil(resumed.notice)
        XCTAssertTrue(resumed.pending(id))
        resumed.receive(sample("installed", next), for: id, now: start.addingTimeInterval(22))
        XCTAssertEqual(resumed.notice?.target, next)
        XCTAssertNil(resumed.notice?.failure)
        XCTAssertNil(resumed.restart(id))
        XCTAssertFalse(resumed.pending(id))
    }

    @MainActor func testFailureWinsEvenIfTrialBuildReportedItsNumber() throws {
        let suite = "restart-failed-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tracker = FirmwareTracker(defaults: defaults)
        let id = UUID(), next = FirmwareInfo.Release(version: "1.9.0", build: 28)
        tracker.receive(FirmwareInfo(installed: next, latest: next, phase: "rebooting", reason: nil,
                        canInstall: false, progress: 100, attempt: "test", target: next), for: id)
        tracker.receive(FirmwareInfo(installed: next, latest: next, phase: "failed", reason: nil,
                        canInstall: false, progress: 100, attempt: "test", target: next, failure: "rollback"), for: id)
        XCTAssertEqual(tracker.notice?.failure, "rollback")
        XCTAssertNil(tracker.restart(id))
    }

    func testLegacyDeviceNeedsBootstrap() throws {
        let info = try JSONDecoder().decode(FirmwareInfo.self, from: Data(
            #"{"installed":null,"latest":null,"phase":"idle","reason":"usb","canInstall":false,"progress":0}"#.utf8))
        XCTAssertTrue(info.message.contains("USB"))
        XCTAssertNil(info.offer)
    }
}
