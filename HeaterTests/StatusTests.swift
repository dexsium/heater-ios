import XCTest
@testable import Heater

final class StatusTests: XCTestCase {
    func testFreshnessRequiresRadioEvidence() throws {
        let decoder = JSONDecoder()
        let stock = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF"}"#.utf8))
        XCTAssertFalse(stock.fresh)
        let fresh = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":1000}"#.utf8))
        XCTAssertTrue(fresh.stablePower)
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":30000}"#.utf8))
        XCTAssertFalse(stale.fresh)
        XCTAssertFalse(stale.stablePower)
    }
    func testTransitionCannotTogglePower() throws {
        let status = try JSONDecoder().decode(HeaterStatus.self, from: Data(#"{"state":"COOLING","radioValid":true,"radioAgeMs":1}"#.utf8))
        XCTAssertFalse(status.stablePower)
    }
    func testUnknownAndStaleErrorsNeverBecomeNoError() throws {
        let decoder = JSONDecoder()
        let unknown = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":1,"errorName":"FUTURE_ERROR"}"#.utf8))
        XCTAssertNil(unknown.russianError)
        let normal = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":1,"errorName":"NORMAL"}"#.utf8))
        XCTAssertEqual(normal.russianError, "Нет ошибок")
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":30000,"errorName":"NORMAL"}"#.utf8))
        XCTAssertNil(stale.russianError)
    }
    func testOnlyLocalAddressesAccepted() {
        for value in ["192.168.4.1", "10.1.2.3", "172.31.0.4", "100.64.0.1", "heater.local"] {
            XCTAssertTrue(DieselPilotAPI.allowedHost(value), value)
        }
        for value in ["8.8.8.8", "172.32.0.1", "example.com", "heater.local.evil.com", "010.1.2.3", "192.168.1.1:80", "user@heater.local"] {
            XCTAssertFalse(DieselPilotAPI.allowedHost(value), value)
        }
    }
    func testFreshnessExpiresWithoutAnotherPoll() async throws {
        let value = try JSONDecoder().decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":29990}"#.utf8))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(value.fresh)
    }
    func testKnownStagesAndUnknownFutureState() throws {
        let values = ["OFF": "Выключен", "STARTUP": "Запуск", "WARMING": "Прогрев", "WARM WAIT": "Ожидание прогрева", "PRE-RUN": "Подготовка к работе", "RUNNING": "Работает", "SHUTDOWN": "Остановка", "SHUTTING": "Завершение работы", "COOLING": "Охлаждение", "FUTURE": "Неизвестное состояние"]
        for (raw, expected) in values {
            let data = try JSONSerialization.data(withJSONObject: ["state": raw])
            XCTAssertEqual(try JSONDecoder().decode(HeaterStatus.self, from: data).russianState, expected)
        }
    }

}
