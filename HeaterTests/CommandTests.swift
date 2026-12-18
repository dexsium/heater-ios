import XCTest
@testable import Heater

private actor FakeAPI: HeaterAPI {
    let response: HeaterStatus
    var commands = 0
    var statusReads = 0
    let loseResponse: Bool
    let delay: UInt64
    let failStatus: Bool
    init(_ json: String, loseResponse: Bool = false, delay: UInt64 = 0, failStatus: Bool = false) throws {
        response = try JSONDecoder().decode(HeaterStatus.self, from: Data(json.utf8))
        self.loseResponse = loseResponse
        self.delay = delay
        self.failStatus = failStatus
    }
    func info(host: String) async throws -> ModuleInfo { throw URLError(.cannotConnectToHost) }
    func status(host: String) async throws -> HeaterStatus { statusReads += 1; if failStatus { throw URLError(.notConnectedToInternet) }; return response }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        commands += 1
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if loseResponse { throw URLError(.timedOut) }
        return Data("OK".utf8)
    }
    func count() -> Int { commands }
    func reads() -> Int { statusReads }
}

final class CommandTests: XCTestCase {
    @MainActor func testPullWaitsForBusyThenReadsOnlyOnce() async throws {
        let api = try FakeAPI(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":30,"case":81}"#)
        let store = HeaterStore(api: api)
        let saved = store.devices
        defer { store.devices = saved }
        let device = SavedDevice(name: "Тест", host: "192.0.2.1")
        store.devices = [device]
        store.busy = true
        let pull = Task { await store.refreshManually(device) }
        try await Task.sleep(for: .milliseconds(100))
        let before = await api.reads()
        XCTAssertEqual(before, 0)
        store.busy = false
        await pull.value
        let reads = await api.reads(), commands = await api.count()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(commands, 0)
        XCTAssertTrue(store.moduleOnline)
        XCTAssertEqual(store.status?.caseTemperatureText, "81 °C")
    }
    @MainActor func testStaleStateDoesNotSendPower() async throws {
        let api = try FakeAPI(#"{"state":"OFF","radioValid":true,"radioAgeMs":30000}"#)
        let store = HeaterStore(api: api)
        await store.command("power", device: SavedDevice(name: "Тест", host: "192.0.2.1"))
        let count = await api.count()
        XCTAssertEqual(count, 0)
    }
    @MainActor func testLostResponseNeverRetriesPower() async throws {
        let api = try FakeAPI(#"{"state":"OFF","radioValid":true,"radioAgeMs":100}"#, loseResponse: true)
        let store = HeaterStore(api: api)
        await store.command("power", device: SavedDevice(name: "Тест", host: "192.0.2.1"))
        let count = await api.count()
        XCTAssertEqual(count, 1)
        let reads = await api.reads()
        XCTAssertEqual(reads, 2)
        XCTAssertNotNil(store.message)
    }
    @MainActor func testSecondTapIsIgnoredWhilePowerIsPending() async throws {
        let api = try FakeAPI(#"{"state":"OFF","radioValid":true,"radioAgeMs":100}"#, loseResponse: true, delay: 300_000_000)
        let store = HeaterStore(api: api)
        let device = SavedDevice(name: "Тест", host: "192.0.2.1")
        let first = Task { await store.command("power", device: device) }
        try await Task.sleep(nanoseconds: 100_000_000)
        await store.command("power", device: device)
        await first.value
        let count = await api.count()
        XCTAssertEqual(count, 1)
    }
    @MainActor func testUnavailableStatusNeverSendsCommand() async throws {
        let api = try FakeAPI(#"{"state":"OFF"}"#, failStatus: true)
        let store = HeaterStore(api: api)
        await store.command("power", device: SavedDevice(name: "Тест", host: "192.0.2.1"))
        let count = await api.count()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(store.message, "Не удалось прочитать состояние. Команда не отправлена.")
    }
}
