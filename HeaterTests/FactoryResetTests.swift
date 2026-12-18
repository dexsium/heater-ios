import XCTest
@testable import Heater

final class FactoryResetTests: XCTestCase {
    func testScopeAndSeparateReceipts() {
        let module = "ABCDEF012345", id = "11111111-1111-1111-1111-111111111111"
        let key = String(repeating: "k", count: 43)
        var challenge = FactoryReset.Message(module_id: module, device_id: id, nonce: "0123456789abcdef0123456789abcdef")
        XCTAssertTrue(challenge.matches(moduleID: module, cloudID: id))
        XCTAssertFalse(challenge.matches(moduleID: "ABCDEF012346", cloudID: id))
        XCTAssertFalse(challenge.matches(moduleID: module, cloudID: "other"))
        let authorization = challenge.mac("authorize", key: key)
        XCTAssertEqual(authorization, "21a210d33340ab25fb5ec82b5dcf8aec886de7b40752da8bb4aeda4279deacd1")
        XCTAssertNotEqual(authorization, challenge.mac("done", key: key))
        challenge.authorization = authorization
        XCTAssertFalse(challenge.matches(moduleID: module, cloudID: id))
    }

    @MainActor func testUnidentifiedModuleCannotBeResetOrRemoved() async {
        let store = HeaterStore(api: FixtureHeaterAPI())
        let saved = store.devices
        defer { store.devices = saved }
        let device = SavedDevice(name: "Тест", host: "192.0.2.1")
        store.devices = [device]
        do { try await store.resetDevice(device); XCTFail("Нельзя сбросить неизвестный модуль") }
        catch { XCTAssertEqual(error as? FactoryReset.Failure, .wrongDevice) }
        XCTAssertEqual(store.devices.map(\.id), [device.id])
        XCTAssertFalse(store.busy)
    }
}
