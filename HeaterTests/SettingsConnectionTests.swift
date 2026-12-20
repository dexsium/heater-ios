import Foundation
import XCTest
@testable import Heater

final class SettingsConnectionTests: XCTestCase {
    private func reading(_ json: String) throws -> HeaterStatus {
        try JSONDecoder().decode(HeaterStatus.self, from: Data(json.utf8))
    }

    private func check(_ connection: SettingsConnection, at time: TimeInterval,
                       module: String, heater: String, file: StaticString = #filePath, line: UInt = #line) {
        let display = connection.display(at: time)
        XCTAssertEqual(display.module, module, file: file, line: line)
        XCTAssertEqual(display.heater, heater, file: file, line: line)
    }

    func testInitialFailureAndRecoveryWithHeaterInStandby() throws {
        var connection = SettingsConnection()
        check(connection, at: 100, module: "Проверяем…", heater: "Нет данных")
        let standby = try reading(#"{"state":"OFF","radioValid":true,"radioAgeMs":5}"#)
        connection.receive(standby, at: 101)
        check(connection, at: 101, module: "Есть связь", heater: "Отвечает")
        connection.failed()
        check(connection, at: 102, module: "Нет связи", heater: "Нет данных")
        connection.receive(standby, at: 103)
        check(connection, at: 103, module: "Есть связь", heater: "Отвечает")
    }

    func testCloudOnlineWithoutHeaterStateOnlyConfirmsModule() throws {
        let data = Data(#"{"online":true,"state":null,"radioValid":true,"radioAgeMs":1}"#.utf8)
        let cloud = try JSONDecoder().decode(CloudDeviceStatus.self, from: data)
        var connection = SettingsConnection()
        connection.receive(try cloud.onlineReading(), at: 0)
        check(connection, at: 0, module: "Есть связь", heater: "Нет данных")
    }

    func testFreshRadioRequiresKnownStateAndWorkingPairedReceiver() throws {
        let ready = #"{"chip":"ready","paired":true,"searching":false}"#
        for radio in [ready, #"{"chip":"timeout","paired":true,"searching":false}"#,
                      #"{"chip":"ready","paired":false,"searching":false}"#,
                      #"{"chip":"ready","paired":true,"searching":true}"#] {
            let status = try reading(#"{"state":"RUNNING","radioValid":true,"radioAgeMs":5,"radio":\#(radio)}"#)
            XCTAssertNotNil(status.radio)
            var connection = SettingsConnection()
            connection.receive(status, at: 0)
            let display = connection.display(at: 0)
            XCTAssertEqual(display.module, "Есть связь")
            XCTAssertEqual(display.heater == "Отвечает", radio == ready, radio)
        }
        for json in [#"{"state":"FUTURE","radioValid":true,"radioAgeMs":0}"#,
                     #"{"state":"UNKNOWN","radioValid":true,"radioAgeMs":1}"#,
                     #"{"state":"OFF","radioValid":false,"radioAgeMs":1}"#,
                     #"{"state":"OFF","radioValid":true}"#, #"{"state":"OFF"}"#] {
            var connection = SettingsConnection()
            connection.receive(try reading(json), at: 0)
            check(connection, at: 0, module: "Есть связь", heater: "Нет данных")
        }
    }

    func testRadioAgesBetweenPollsIndependentlyOfModule() throws {
        var connection = SettingsConnection()
        connection.receive(try reading(#"{"state":"COOLING","radioValid":true,"radioAgeMs":29950}"#), at: 42)
        check(connection, at: 42, module: "Есть связь", heater: "Отвечает")
        check(connection, at: 42.2, module: "Есть связь", heater: "Нет ответа")
    }

    func testAlreadyStaleRadioDoesNotStartAnotherWaitingPeriod() throws {
        for json in [#"{"state":"OFF","radioValid":true,"radioAgeMs":30000}"#,
                     #"{"state":"UNKNOWN","radioValid":false,"radioAgeMs":55000}"#] {
            var connection = SettingsConnection()
            connection.receive(try reading(json), at: 0)
            check(connection, at: 0, module: "Есть связь", heater: "Нет ответа")
        }
    }

    func testRepeatedModuleResponsesWithoutRadioThenRecovery() throws {
        let missing = try reading(#"{"state":"UNKNOWN","radioValid":false}"#)
        var connection = SettingsConnection()
        for time: TimeInterval in [0, 9, 18, 27] {
            connection.receive(missing, at: time)
            check(connection, at: time, module: "Есть связь", heater: "Нет данных")
        }
        connection.receive(missing, at: 31)
        check(connection, at: 31, module: "Есть связь", heater: "Нет ответа")
        connection.receive(try reading(#"{"state":"RUNNING","radioValid":true,"radioAgeMs":0}"#), at: 32)
        check(connection, at: 32, module: "Есть связь", heater: "Отвечает")
    }

    func testMissingModulePollsInvalidateBothIndicators() throws {
        var connection = SettingsConnection()
        connection.receive(try reading(#"{"state":"RUNNING","radioValid":true,"radioAgeMs":0}"#), at: 0)
        check(connection, at: 0, module: "Есть связь", heater: "Отвечает")
        check(connection, at: 14, module: "Нет связи", heater: "Нет данных")
    }
}
