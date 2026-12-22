import XCTest
@testable import Heater

private final class SecondRadioFixture: HeaterAPI {
    let build: Int
    let pairedSlot: Int
    var posted: [(String, [String: String])] = []
    var localReads = 0
    var count = 1
    var limit = 6
    var valid = true
    var firstState = "OFF"
    init(build: Int = 44, pairedSlot: Int = 2) {
        self.build = build
        self.pairedSlot = pairedSlot
    }
    func info(host: String) async throws -> ModuleInfo {
        var fields: [String: Any] = ["moduleID": "112233AABBCC", "wifiMode": "STA", "firmwareBuild": build,
                                      "radioApi": 1, "dualV1": true, "secondPaired": count > 1, "cloudConnected": true]
        if build >= 48 {
            fields["heaterCount"] = count
            fields["heaterCapacity"] = limit
            fields["heaterRegistryValid"] = valid
        }
        return try JSONDecoder().decode(ModuleInfo.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    func status(host: String) async throws -> HeaterStatus {
        localReads += 1
        let fields: [String: Any] = ["state": firstState, "version": "V1", "radioAgeMs": 8,
                                     "radioValid": true, "radio": ["chip": "ready", "paired": true, "searching": false] as [String: Any]]
        return try JSONDecoder().decode(HeaterStatus.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    func radioPost(host: String, path: String, fields: [String: String]) async throws -> Data {
        posted.append((path, fields))
        count += 1
        return try JSONSerialization.data(withJSONObject: ["phase": "paired", "protocol": "V1", "slot": pairedSlot] as [String: Any])
    }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        XCTFail("No legacy pairing or LAN command should be sent")
        throw URLError(.unsupportedURL)
    }
}

final class DualV1Tests: XCTestCase {
    private func primary() -> SavedDevice {
        SavedDevice(name: "Первая", host: "192.168.1.2", cloudDeviceID: "main",
                    cloudBaseURL: CloudDefaults.address, moduleID: "112233AABBCC")
    }

    @MainActor func testIndependentCardsAndRestoreWithReversedOrder() throws {
        let prefs = UserDefaults.standard
        let previous = prefs.data(forKey: "devices")
        defer { prefs.set(previous, forKey: "devices") }
        let store = HeaterStore(api: SecondRadioFixture())
        let first = primary()
        store.devices = [first]
        let remote = try JSONDecoder().decode([CloudDeviceSummary].self, from: Data(#"""
        [
          {"device_id":"main_h2","module_id":"112233AABBCC","parent_id":"main","slot":2},
          {"device_id":"main","module_id":"112233AABBCC"}
        ]
        """#.utf8))
        store.restoreCards(remote)
        store.discoverSecond("wrong_h2", on: first)
        store.restoreCards(remote)
        XCTAssertEqual(store.devices.count, 2)
        XCTAssertEqual(store.devices.first?.id, first.id)
        XCTAssertEqual(store.devices.first?.name, "Первая")
        XCTAssertEqual(store.devices.first?.host, first.host)
        let child = try XCTUnwrap(store.secondDevice(for: first))
        XCTAssertNotEqual(child.id, first.id)
        XCTAssertTrue(child.isSecond && child.validTarget)
        XCTAssertEqual(child.host, "")
        XCTAssertNil(child.second("main_h2_h2"))
        let reload = HeaterStore(api: SecondRadioFixture())
        XCTAssertEqual(reload.secondDevice(for: first)?.id, child.id)
    }

    @MainActor func testInvalidChildCannotFallBackToPrimaryLAN() async throws {
        let api = SecondRadioFixture()
        let store = HeaterStore(api: api)
        var child = try XCTUnwrap(primary().second("main_h2"))
        child.host = primary().host
        child.cloudDeviceID = nil
        do {
            _ = try await store.commandRoute(child)
            XCTFail("missing child ID should fail closed")
        } catch {}
        let fallback = await DeviceRadioReadings.localFallback(for: child, store: store)
        XCTAssertNil(fallback)
        XCTAssertEqual(api.localReads, 0)
        XCTAssertTrue(api.posted.isEmpty)
    }

    @MainActor private func pair(_ api: SecondRadioFixture, slot: Int = 2) async throws {
        _ = try await RadioPairing.run(api: api, host: primary().host, expectedID: primary().moduleID,
                                       version: "V1", slot: slot) { _ in }
    }

    @MainActor func testDedicatedPostOnlyAndNoPrimaryVerification() async throws {
        let api = SecondRadioFixture()
        try await pair(api)
        XCTAssertEqual(api.posted.count, 1)
        XCTAssertEqual(api.posted.first?.0, "/api/v1/radio/pair-second")
        XCTAssertEqual(api.posted.first?.1["slot"], "2")
        XCTAssertEqual(api.posted.first?.1["version"], "V1")
        XCTAssertEqual(api.posted.first?.1["module"], primary().moduleID)
        XCTAssertEqual(api.localReads, 1)
        do { try await pair(api); XCTFail("already paired") } catch {}
        XCTAssertEqual(api.posted.count, 1)
        let mismatch = SecondRadioFixture(pairedSlot: 1)
        do { try await pair(mismatch); XCTFail("wrong slot") }
        catch { XCTAssertEqual((error as? RadioExchange.Failure)?.code, "second_verify") }
        XCTAssertEqual(mismatch.posted.count, 1)
    }

    @MainActor func testNoPostOnOldFirmwareRunningPrimaryOrProtectedPrimary() async {
        let old = SecondRadioFixture(build: 43)
        do { try await pair(old); XCTFail("requires 44") } catch {}
        XCTAssertTrue(old.posted.isEmpty)
        let active = SecondRadioFixture()
        active.firstState = "RUNNING"
        do { try await pair(active); XCTFail("first heater running") } catch {}
        XCTAssertTrue(active.posted.isEmpty)
        let bound = SecondRadioFixture()
        do {
            _ = try await RadioPairing.run(api: bound, host: primary().host,
                expectedID: primary().moduleID, version: "V1") { _ in }
            XCTFail("protected primary")
        } catch {}
        XCTAssertTrue(bound.posted.isEmpty)
    }

    @MainActor func testEveryAdditionalSlotRequiresExactNextNumberAndConfirmation() async throws {
        for slot in 2...6 {
            let api = SecondRadioFixture(build: 48, pairedSlot: slot)
            api.count = slot - 1
            try await pair(api, slot: slot)
            XCTAssertEqual(api.posted.count, 1)
            XCTAssertEqual(api.posted.first?.1["slot"], String(slot))
            XCTAssertEqual(api.posted.first?.0, "/api/v1/radio/pair-second")
            do { try await pair(api, slot: slot); XCTFail("repeated pair") } catch {}
            XCTAssertEqual(api.posted.count, 1)
        }
        let wrong = SecondRadioFixture(build: 48, pairedSlot: 2)
        wrong.count = 2
        do { try await pair(wrong, slot: 3); XCTFail("reply from #2") }
        catch { XCTAssertEqual((error as? RadioExchange.Failure)?.code, "second_verify") }
        let stale = SecondRadioFixture(build: 48, pairedSlot: 3)
        do { try await pair(stale, slot: 3); XCTFail("skipped #2") } catch {}
        stale.count = 2
        do {
            _ = try await RadioPairing.run(api: stale, host: primary().host, expectedID: primary().moduleID,
                version: "V1", slot: 3, allowed: { false }) { _ in }
            XCTFail("module no longer selected")
        } catch {}
        stale.limit = 2
        do { try await pair(stale, slot: 3); XCTFail("capacity") }
        catch { XCTAssertEqual((error as? RadioExchange.Failure)?.code, "capacity") }
        stale.limit = 6
        stale.valid = false
        do { try await pair(stale, slot: 3); XCTFail("damaged registry") } catch {}
        XCTAssertTrue(stale.posted.isEmpty)
    }

    @MainActor func testDuplicateModulePreservesFirstCardAndWrongScreenCannotSend() async throws {
        let prefs = UserDefaults.standard
        let previous = prefs.data(forKey: "devices")
        defer { prefs.set(previous, forKey: "devices") }
        let api = SecondRadioFixture()
        let store = HeaterStore(api: api)
        var local = primary()
        local.cloudBaseURL = nil
        local.cloudDeviceID = nil
        local.name = "Большая комната"
        store.devices = [local]
        store.select(UUID())
        await store.command("power", device: local, desiredPower: true)
        XCTAssertEqual(api.localReads, 0)
        XCTAssertTrue(store.saveConnectedModule(primary()))
        XCTAssertTrue(store.saveConnectedModule(primary()))
        var foreign = primary()
        foreign.cloudDeviceID = "elsewhere"
        XCTAssertFalse(store.saveConnectedModule(foreign))
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual(store.devices.first?.id, local.id)
        XCTAssertEqual(store.devices.first?.name, local.name)
        XCTAssertEqual(store.devices.first?.cloudDeviceID, "main")
    }

    func testServerRoutingRequiresMatchingParentAndSlot() throws {
        func status(_ data: String) throws -> CloudDeviceStatus {
            try JSONDecoder().decode(CloudDeviceStatus.self, from: Data(data.utf8))
        }
        let legacy = try status(#"{"online":true,"secondDeviceID":"main_h2"}"#)
        XCTAssertEqual(legacy.attachedIDs, ["main_h2"])
        let first = try status(#"{"online":true,"secondDeviceID":"main_h2","heaterIDs":["main_h2","main_h3"]}"#)
        XCTAssertTrue(first.belongs(to: "main"))
        XCTAssertFalse(first.belongs(to: "main_h2"))
        let confused = try status(#"{"online":true,"heaterIDs":["main_h3","main_h2"]}"#)
        XCTAssertFalse(confused.belongs(to: "main"))
        let third = try status(#"{"online":true,"parent_id":"main","slot":3}"#)
        XCTAssertTrue(third.belongs(to: "main_h3"))
        for wrong in ["main", "main_h2", "main_h03", "other_h3", "main_h2_h3"] {
            XCTAssertFalse(third.belongs(to: wrong))
        }
        let longID = String(repeating: "A", count: 128)
        XCTAssertEqual(HeaterRoute.childSlot(longID + "_h6", parent: longID), 6)
        XCTAssertNil(HeaterRoute.childSlot(longID + "A_h6", parent: longID + "A"))
    }

    @MainActor func testSixCardsKeepNamesAndNumbersOnRestoreAndCannotResetModule() async throws {
        let prefs = UserDefaults.standard
        let previous = prefs.data(forKey: "devices")
        defer { prefs.set(previous, forKey: "devices") }
        let api = SecondRadioFixture()
        let store = HeaterStore(api: api)
        let first = primary()
        store.devices = [first]
        let records = (2...6).reversed().map { slot -> [String: Any] in
            ["device_id": "main_h\(slot)", "module_id": "112233AABBCC", "parent_id": "main", "slot": slot]
        }
        let remote = try JSONDecoder().decode([CloudDeviceSummary].self,
            from: JSONSerialization.data(withJSONObject: records))
        store.restoreCards(remote)
        XCTAssertEqual(store.devices.compactMap(\.heaterNumber), Array(1...6))
        guard store.devices.count == 6 else { return }
        store.devices[2].name = "У окна"
        let ids = store.devices.map(\.id)
        store.restoreCards(remote)
        let reload = HeaterStore(api: api)
        XCTAssertEqual(reload.devices.map(\.id), ids)
        XCTAssertEqual(reload.devices[2].name, "У окна")
        XCTAssertTrue(reload.hasChildren(first))
        for card in reload.devices {
            do { try await reload.resetDevice(card); XCTFail("reset") } catch {}
            do { try await reload.rebootSingle(card); XCTFail("reboot") } catch {}
        }
        var damaged = reload.devices[2]
        damaged.parentCloudID = nil
        damaged.host = first.host
        XCTAssertTrue(damaged.isSecond)
        do { _ = try await reload.commandRoute(damaged); XCTFail("missing parent") } catch {}
        XCTAssertEqual(api.localReads, 0)
        XCTAssertTrue(api.posted.isEmpty)
    }

    private func sample(_ state: String, seq: Int, parent: String = "main") throws -> CloudDeviceStatus {
        let fields: [String: Any] = ["online": true, "version": "V1", "state": state, "radioValid": true,
                                     "radioAgeMs": 300, "radioSeq": seq, "commandPending": false,
                                     "slot": 2, "parent_id": parent]
        return try JSONDecoder().decode(CloudDeviceStatus.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @MainActor func testNoCrossConfirmationOrRepeatAfterLostWriteReply() async throws {
        let old = try sample("OFF", seq: 7)
        let foreign = try sample("RUNNING", seq: 8, parent: "another")
        let stale = try sample("RUNNING", seq: 7)
        let new = try sample("STARTUP", seq: 9)
        XCTAssertFalse(old.belongs(to: "main"))
        var replies = [old, foreign, stale, new]
        var writes = 0
        let outcome = await DualPower.perform(start: true, id: "main_h2", allowed: { true }, read: {
            guard !replies.isEmpty else { throw URLError(.timedOut) }
            return replies.removeFirst()
        }, write: {
            writes += 1
            throw URLError(.timedOut)
        }, pause: {})
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(outcome, .confirmed("Запуск"))
        XCTAssertTrue(replies.isEmpty)
        let stop = await DualPower.perform(start: false, id: "main_h2", allowed: { true },
                                            read: { old }, write: { writes += 1; return "unknown" }, pause: {})
        XCTAssertEqual(stop, .already)
        let invalid = await DualPower.perform(start: true, id: "main_h2", allowed: { true },
                                               read: { foreign }, write: { writes += 1; return "unknown" }, pause: {})
        XCTAssertEqual(invalid, .unavailable)
        XCTAssertEqual(writes, 1)
    }
}
