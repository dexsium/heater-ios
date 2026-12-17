import XCTest
@testable import Heater

final class StatusTests: XCTestCase {
    func testPumpFrequencyRequiresFreshV2Telemetry() throws {
        let decoder = JSONDecoder()
        let fresh = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"RUNNING","version":"V2","radioValid":true,"radioAgeMs":1,"pump":3.2}"#.utf8))
        XCTAssertEqual(fresh.pumpFrequencyText, "3,2 Гц")
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"RUNNING","version":"V2","radioValid":true,"radioAgeMs":30000,"pump":3.2}"#.utf8))
        XCTAssertNil(stale.pumpFrequencyText)
    }
    func testOldSavedDeviceCanStillBeRead() throws {
        let saved = try JSONDecoder().decode(SavedDevice.self, from: Data(#"{"id":"2399C92A-5A40-494F-BEB2-50A9BA1516E9","name":"Отопитель","host":"192.168.1.1"}"#.utf8))
        XCTAssertNil(saved.moduleID)
        XCTAssertNil(saved.enteredSSID)
    }
    func testCaseTemperatureUsesOnlyValidFreshV2Frames() throws {
        let decoder = JSONDecoder()
        func read(_ field: String, valid: Bool = true, age: Int = 0, version: String = "V2") throws -> HeaterStatus {
            try decoder.decode(HeaterStatus.self, from: Data("{\"state\":\"RUNNING\",\"version\":\"\(version)\",\"radioValid\":\(valid),\"radioAgeMs\":\(age)\(field)}".utf8))
        }
        let fresh = try read(",\"case\":126")
        XCTAssertEqual(fresh.caseTemperatureText, "126 °C")
        XCTAssertEqual(fresh.caseTemperatureDiagnosticText, fresh.caseTemperatureText)
        XCTAssertEqual(try read(",\"case\":0").caseTemperatureText, "0 °C")
        for field in ["", ",\"case\":null", ",\"case\":\"bad\"", ",\"case\":-1", ",\"case\":256", ",\"case\":2.5"] {
            let status = try read(field)
            XCTAssertEqual(status.caseTemperatureText, "— °C")
            XCTAssertEqual(status.caseTemperatureDiagnosticText, "Нет данных")
        }
        XCTAssertEqual(try read(",\"case\":126", valid: false).caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126", age: 30000).caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126", version: "V1").caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126").caseTemperatureText, "126 °C") // connection restored
    }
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
