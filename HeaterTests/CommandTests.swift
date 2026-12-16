import XCTest
@testable import Heater

private actor FakeAPI: HeaterAPI {
    let response: HeaterStatus
    var commands = 0
    let loseResponse: Bool
    init(_ json: String, loseResponse: Bool = false) throws {
        response = try JSONDecoder().decode(HeaterStatus.self, from: Data(json.utf8))
        self.loseResponse = loseResponse
    }
    func info(host: String) async throws -> ModuleInfo { throw URLError(.cannotConnectToHost) }
    func status(host: String) async throws -> HeaterStatus { response }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        commands += 1
        if loseResponse { throw URLError(.timedOut) }
        return Data("OK".utf8)
    }
    func count() -> Int { commands }
}

final class CommandTests: XCTestCase {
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
        XCTAssertNotNil(store.message)
    }
}
