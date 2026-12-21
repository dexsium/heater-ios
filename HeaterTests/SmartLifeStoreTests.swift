import Foundation
import XCTest
@testable import Heater

private final class MemorySmartLifeVault: SmartLifeSaving {
    var link: SmartLifeLink?
    var rejectSave = false
    var rejectForget = false
    private var namespace: UUID?
    private var cards = [SmartLifeDevice]()

    func load() throws -> SmartLifeLink? { link }

    func save(_ link: SmartLifeLink) throws {
        if rejectSave { throw URLError(.cannotWriteToFile) }
        self.link = link
    }

    func forget() throws {
        if rejectForget { throw URLError(.cannotWriteToFile) }
        link = nil
        namespace = nil
        cards = []
    }

    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice] {
        link.namespace == namespace ? cards : []
    }

    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink) {
        namespace = link.namespace
        cards = devices.map {
            SmartLifeDevice(id: $0.id, name: $0.name, category: $0.category,
                            online: nil, productName: $0.productName, status: [])
        }
    }
}

// Hold a single reply across a navigation or account change, even if the caller cancelled.
@MainActor private final class SmartLifeReplyGate {
    let started = XCTestExpectation(description: "Request in progress")
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation {
            continuation = $0
            started.fulfill()
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor private final class SmartLifeServiceStub: SmartLifeServing {
    var list: Result<[SmartLifeDevice], URLError>
    var values: Result<[SmartLifeStatus], URLError> = .success([])
    var schema: Result<[SmartLifeSpecification], URLError> = .success([])
    var listGate: SmartLifeReplyGate?
    var statusGate: SmartLifeReplyGate?
    var schemaGate: SmartLifeReplyGate?
    var listCalls = 0
    var statusCalls = [String]()
    var schemaCalls = [String]()

    init(_ devices: [SmartLifeDevice]) { list = .success(devices) }

    func devices() async throws -> [SmartLifeDevice] {
        listCalls += 1
        let reply = list
        await listGate?.wait()
        return try reply.get()
    }

    func status(id: String) async throws -> [SmartLifeStatus] {
        statusCalls.append(id)
        let reply = values
        await statusGate?.wait()
        return try reply.get()
    }

    func specifications(id: String) async throws -> [SmartLifeSpecification] {
        schemaCalls.append(id)
        let reply = schema
        await schemaGate?.wait()
        return try reply.get()
    }
}

final class SmartLifeStoreTests: XCTestCase {
    private let first = SmartLifeAccount(region: .centralEurope, clientID: "test", secret: "demo", uid: "first")
    private let second = SmartLifeAccount(region: .westernUS, clientID: "test", secret: "demo", uid: "second")
    private let temperature = SmartLifeSpecification(code: "temp_current", values: #"{"scale":1,"unit":"℃"}"#)

    private func device(_ id: String, name: String = "Дом", battery: Double = 71) -> SmartLifeDevice {
        SmartLifeDevice(id: id, name: name, category: "wsdcg", online: true, productName: "Sensor",
                        status: [.init(code: "battery_percentage", value: .number(battery))])
    }

    @MainActor func testImportDeduplicatesByIDAndRefreshDropsRemovedDeviceDetails() async {
        let vault = MemorySmartLifeVault()
        let client = SmartLifeServiceStub([device("a"), device(""), device("b"), device("a", name: "Дубликат")])
        let store = SmartLifeStore(vault: vault) { _ in client }
        let invalid = SmartLifeAccount(region: .china, clientID: "test", secret: "demo", uid: "../uid")
        let validation = await store.connect(invalid)
        XCTAssertNotNil(validation)
        XCTAssertEqual(client.listCalls, 0)
        let message = await store.connect(first)
        XCTAssertNil(message)
        XCTAssertTrue(store.linked)
        XCTAssertEqual(store.devices, [device("a"), device("b")])
        XCTAssertEqual(vault.link?.account, first)
        XCTAssertNotNil(store.checked)
        await store.refresh()
        XCTAssertEqual(client.listCalls, 1)
        await store.read(id: "not-in-list")
        await store.read(id: "a")
        XCTAssertEqual(client.statusCalls, ["a"])
        client.list = .success([device("b", name: "Гараж")])
        await store.refresh(force: true)
        XCTAssertEqual(client.listCalls, 2)
        XCTAssertEqual(store.devices, [device("b", name: "Гараж")])
        XCTAssertTrue(store.detail.id.isEmpty)
        XCTAssertNil(store.detail.readAt)
    }

    @MainActor func testOfflineRestartRestoresOnlyCardsOwnedByCurrentLink() async {
        let vault = MemorySmartLifeVault()
        let client = SmartLifeServiceStub([device("a")])
        let original = SmartLifeStore(vault: vault) { _ in client }
        _ = await original.connect(first)
        client.list = .failure(URLError(.notConnectedToInternet))
        client.values = .failure(URLError(.notConnectedToInternet))
        let reopened = SmartLifeStore(vault: vault) { _ in client }
        await reopened.refresh()
        XCTAssertTrue(reopened.linked)
        XCTAssertEqual(reopened.devices.map(\.id), ["a"])
        XCTAssertNil(reopened.devices.first?.online)
        XCTAssertEqual(reopened.devices.first?.status, [])
        XCTAssertNil(reopened.checked)
        XCTAssertNotNil(reopened.listError)
        await reopened.read(id: "a")
        XCTAssertTrue(reopened.detail.rows.isEmpty)
        XCTAssertNil(reopened.detail.readAt)
        XCTAssertNotNil(reopened.detail.issue)
        // A replaced keychain link can coexist with an older cache after an interrupted write.
        vault.link = SmartLifeLink(account: second, namespace: UUID())
        let differentOwner = SmartLifeStore(vault: vault) { _ in client }
        differentOwner.restore()
        XCTAssertTrue(differentOwner.linked)
        XCTAssertTrue(differentOwner.devices.isEmpty)
    }

    @MainActor func testListingFallbackMissingSchemaRecoveryAndLastGoodReading() async {
        let client = SmartLifeServiceStub([device("a")])
        let store = SmartLifeStore(vault: MemorySmartLifeVault()) { _ in client }
        _ = await store.connect(first)
        client.values = .failure(URLError(.badServerResponse))
        client.schema = .failure(URLError(.badServerResponse))
        await store.read(id: "a")
        XCTAssertEqual(store.detail.rows.map(\.value), ["71 %"])
        XCTAssertEqual(store.detail.readAt, store.checked)
        XCTAssertNotNil(store.detail.issue)
        client.values = .success([.init(code: "temp_current", value: .number(-95))])
        await store.read(id: "a")
        XCTAssertEqual(store.detail.rows.map(\.value), ["−95"])
        XCTAssertTrue(store.detail.rawUnits)
        XCTAssertNil(store.detail.issue)
        client.schema = .success([temperature])
        await store.read(id: "a")
        XCTAssertEqual(store.detail.rows.map(\.value), ["−9,5 °C"])
        XCTAssertFalse(store.detail.rawUnits)
        let stamp = store.detail.readAt
        client.values = .failure(URLError(.timedOut))
        await store.read(id: "a")
        XCTAssertNotNil(store.detail.issue)
        XCTAssertEqual(store.detail.readAt, stamp)
        XCTAssertEqual(store.detail.rows.map(\.value), ["−9,5 °C"])
        XCTAssertFalse(store.detail.loading)
    }

    @MainActor func testEmptyStatusUsesCurrentListButNeverOverwritesNewerReadings() async {
        let client = SmartLifeServiceStub([device("a")])
        let store = SmartLifeStore(vault: MemorySmartLifeVault()) { _ in client }
        _ = await store.connect(first)
        let gate = SmartLifeReplyGate()
        client.statusGate = gate
        let pending = Task { await store.read(id: "a") }
        await fulfillment(of: [gate.started], timeout: 3)
        client.list = .success([device("a", battery: 62)])
        await store.refresh(force: true)
        gate.release()
        await pending.value
        XCTAssertEqual(store.detail.rows.map(\.value), ["62 %"])
        XCTAssertEqual(store.detail.readAt, store.checked)
        XCTAssertNotNil(store.detail.issue)
        client.values = .success([.init(code: "temp_current", value: .number(123))])
        client.schema = .success([temperature])
        await store.read(id: "a")
        XCTAssertEqual(client.schemaCalls, ["a", "a"])
        XCTAssertEqual(store.detail.rows.map(\.value), ["12,3 °C"])
        let stamp = store.detail.readAt
        client.values = .success([])
        await store.read(id: "a")
        XCTAssertEqual(store.detail.rows.map(\.value), ["12,3 °C"])
        XCTAssertEqual(store.detail.readAt, stamp)
        XCTAssertNotNil(store.detail.issue)
    }

    @MainActor func testFailedReplacementAndFailedForgetPreserveCurrentAccount() async throws {
        let vault = MemorySmartLifeVault()
        let client = SmartLifeServiceStub([device("a")])
        let store = SmartLifeStore(vault: vault) { _ in client }
        _ = await store.connect(first)
        let saved = try XCTUnwrap(vault.link)
        let stamp = store.checked
        client.list = .failure(URLError(.timedOut))
        let networkError = await store.connect(second)
        XCTAssertNotNil(networkError)
        client.list = .success([])
        let emptyError = await store.connect(second)
        XCTAssertNotNil(emptyError)
        client.list = .success([device("b")])
        vault.rejectSave = true
        let storageError = await store.connect(second)
        XCTAssertNotNil(storageError)
        vault.rejectForget = true
        XCTAssertFalse(store.disconnect())
        XCTAssertTrue(store.linked)
        XCTAssertFalse(store.importing)
        XCTAssertEqual(store.devices, [device("a")])
        XCTAssertEqual(store.checked, stamp)
        XCTAssertEqual(vault.link, saved)
        XCTAssertEqual(vault.catalog(for: saved).map(\.id), ["a"])
        vault.rejectForget = false
        XCTAssertTrue(store.disconnect())
        XCTAssertNil(vault.link)
        XCTAssertTrue(vault.catalog(for: saved).isEmpty)
        XCTAssertFalse(store.linked)
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertNil(store.checked)
        XCTAssertNil(store.listError)
    }

    @MainActor func testSwapWithSameDeviceIDRejectsOldStatusListAndSchema() async {
        let vault = MemorySmartLifeVault()
        let old = SmartLifeServiceStub([device("shared")])
        old.values = .success([.init(code: "temp_current", value: .number(194))])
        old.schema = .success([temperature])
        let new = SmartLifeServiceStub([device("shared", name: "Дача")])
        new.values = .success([.init(code: "temp_current", value: .number(23))])
        new.schema = .success([.init(code: "temp_current", values: #"{"scale":0,"unit":"℃"}"#)])
        let store = SmartLifeStore(vault: vault) { $0 == self.first ? old : new }
        _ = await store.connect(first)
        let oldNamespace = vault.link?.namespace
        await store.read(id: "shared")
        XCTAssertEqual(store.detail.rows.map(\.value), ["19,4 °C"])
        let listing = SmartLifeReplyGate()
        let reading = SmartLifeReplyGate()
        old.listGate = listing
        old.statusGate = reading
        let staleList = Task { await store.refresh(force: true) }
        let staleRead = Task { await store.read(id: "shared") }
        await fulfillment(of: [listing.started, reading.started], timeout: 3)
        let message = await store.connect(second)
        XCTAssertNil(message)
        XCTAssertNotEqual(vault.link?.namespace, oldNamespace)
        XCTAssertTrue(store.detail.rows.isEmpty)
        await store.read(id: "shared")
        listing.release()
        reading.release()
        await staleList.value
        await staleRead.value
        XCTAssertEqual(new.schemaCalls, ["shared"])
        XCTAssertEqual(store.devices, [device("shared", name: "Дача")])
        XCTAssertEqual(store.detail.rows.map(\.value), ["23 °C"])
        XCTAssertFalse(store.loading)
        XCTAssertFalse(store.detail.loading)
        let restarted = SmartLifeStore(vault: vault) { _ in new }
        restarted.restore()
        XCTAssertEqual(restarted.devices.first?.name, "Дача")
    }

    @MainActor func testLateSchemaCannotReplaceNewSelection() async {
        let client = SmartLifeServiceStub([device("a"), device("b")])
        let store = SmartLifeStore(vault: MemorySmartLifeVault()) { _ in client }
        _ = await store.connect(first)
        let gate = SmartLifeReplyGate()
        client.values = .success([.init(code: "temp_current", value: .number(237))])
        client.schema = .success([temperature])
        client.schemaGate = gate
        let firstRead = Task { await store.read(id: "a") }
        await fulfillment(of: [gate.started], timeout: 3)
        client.schemaGate = nil
        client.values = .success([.init(code: "switch", value: .bool(false))])
        client.schema = .success([.init(code: "switch", type: "Boolean")])
        await store.read(id: "b")
        gate.release()
        await firstRead.value
        XCTAssertEqual(store.detail.id, "b")
        XCTAssertEqual(store.detail.rows.map(\.value), ["Выкл."])
        XCTAssertFalse(store.detail.loading)
    }

    @MainActor func testDisconnectDuringImportCannotRecreateSavedLink() async {
        let vault = MemorySmartLifeVault()
        let client = SmartLifeServiceStub([device("a")])
        let store = SmartLifeStore(vault: vault) { _ in client }
        _ = await store.connect(first)
        let gate = SmartLifeReplyGate()
        client.listGate = gate
        let pending = Task { await store.connect(self.second) }
        await fulfillment(of: [gate.started], timeout: 3)
        XCTAssertTrue(store.importing)
        XCTAssertTrue(store.disconnect())
        gate.release()
        let result = await pending.value
        XCTAssertNotNil(result)
        XCTAssertFalse(store.importing)
        XCTAssertFalse(store.linked)
        XCTAssertNil(vault.link)
        XCTAssertTrue(store.devices.isEmpty)
    }
}
