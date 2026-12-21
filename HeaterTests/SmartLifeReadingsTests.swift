import XCTest
@testable import Heater

final class SmartLifeReadingsTests: XCTestCase {
    func testStatusUsesNativeJSONAndPreservesFalseZeroAndNull() throws {
        let json = #"""
        [
            {"code":"switch","value":false},
            {"code":"countdown","value":0},
            {"code":"custom","value":["white",null,{"number":-1.25}]}
        ]
        """#
        let decoder = JSONDecoder()
        let status = try decoder.decode([SmartLifeStatus].self, from: Data(json.utf8))
        XCTAssertEqual(status, [
            .init(code: "switch", value: .bool(false)),
            .init(code: "countdown", value: .number(0)),
            .init(code: "custom", value: .array([.string("white"), .null, .object(["number": .number(-1.25)])]))
        ])
        XCTAssertEqual(try decoder.decode([SmartLifeStatus].self, from: JSONEncoder().encode(status)), status)
        XCTAssertEqual(SmartLifeReadings.rows(status: status).map(\.value), ["Выкл.", "0", "white, —, number = −1,25"])
    }

    func testSpecificationsAcceptTuyaJSONStringAndObject() throws {
        let json = #"""
        [
            {"code":"va_temperature","name":"Temperature","type":"Integer","values":"{\"scale\":1,\"unit\":\"℃\"}"},
            {"code":"va_humidity","type":"Integer","values":{"scale":1,"unit":""}},
            {"code":"battery_percentage","type":"Integer","values":{"scale":0,"unit":"%"}},
            {"code":"custom_dp","name":"  Уровень воды  ","type":"Integer","values":{"scale":"2","unit":"см"}}
        ]
        """#
        let specs = try JSONDecoder().decode([SmartLifeSpecification].self, from: Data(json.utf8))
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "va_temperature", value: .number(-75)),
            .init(code: "va_humidity", value: .number(457)),
            .init(code: "battery_percentage", value: .number(0)),
            .init(code: "custom_dp", value: .string("109"))
        ], specifications: specs)
        XCTAssertEqual(rows.map(\.title), ["Температура", "Влажность", "Заряд батареи", "Уровень воды"])
        XCTAssertEqual(rows.map(\.value), ["−7,5 °C", "45,7 %", "0 %", "1,09 см"])
    }

    func testPowerMeterUsesEachStatusOwnSpecification() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "cur_voltage", value: .number(2321)),
            .init(code: "cur_current", value: .number(800)),
            .init(code: "cur_power", value: .number(1857)),
            .init(code: "add_ele", value: .number(12004))
        ], specifications: [
            .init(code: "cur_current", values: #"{"scale":0,"unit":"mA"}"#),
            .init(code: "cur_power", values: #"{"scale":1,"unit":"W"}"#),
            .init(code: "add_ele", values: #"{"scale":3,"unit":"kWh"}"#),
            .init(code: "cur_voltage", values: #"{"scale":1,"unit":"V"}"#)
        ])
        XCTAssertEqual(rows.map(\.value), ["232,1 В", "800 мА", "185,7 Вт", "12,004 кВт·ч"])
    }

    func testMissingAndMalformedMetadataNeverGuessScaleOrDropReadings() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "temp_current", value: .number(-238)),
            .init(code: "humidity_value", value: .number(551)),
            .init(code: "cur_power", value: .number(1234)),
            .init(code: "custom_mode", value: .string("0007")),
            .init(code: "unknown", value: .null),
            .init(code: "battery_percentage", value: .number(74))
        ], specifications: [
            .init(code: "humidity_value", values: "{"),
            .init(code: "cur_power", values: #"{"scale":999999}"#),
            .init(code: "custom_mode", name: "   ", type: "Enum"),
            .init(code: "unused")
        ])
        XCTAssertEqual(rows.map(\.value), ["−238", "551", "1234", "0007", "—", "74 %"])
        XCTAssertEqual(rows[3].title, "custom_mode")
        XCTAssertTrue(SmartLifeReadings.rows(status: []).isEmpty)
    }

    func testStableIDsAcrossUpdatesAndRepeatedChannelCodes() {
        let first = SmartLifeReadings.rows(status: [
            .init(code: "switch_1", value: .bool(false)),
            .init(code: "switch_12", value: .bool(true)),
            .init(code: "switch_1", value: .bool(true))
        ], specifications: [.init(code: "switch_1"), .init(code: "switch_1")])
        let next = SmartLifeReadings.rows(status: [
            .init(code: "switch_12", value: .bool(false)),
            .init(code: "switch_1", value: .bool(true))
        ])
        XCTAssertEqual(first.map(\.title), ["Канал 1", "Канал 12", "Канал 1"])
        XCTAssertEqual(first.map(\.value), ["Выкл.", "Вкл.", "Вкл."])
        XCTAssertEqual(Set(first.map(\.id)).count, 3)
        XCTAssertEqual(next.map(\.id), [first[1].id, first[0].id])
    }

    func testLockAndContactPolarityAndSensorStates() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "lock_motor_state", value: .bool(true)),
            .init(code: "lock_motor_state", value: .bool(false)),
            .init(code: "doorcontact_state", value: .bool(true)),
            .init(code: "doorcontact_state", value: .bool(false)),
            .init(code: "battery_state", value: .string("low")),
            .init(code: "pir_state", value: .string("pir")),
            .init(code: "watersensor_state", value: .string("alarm"))
        ])
        XCTAssertEqual(rows.map(\.value), ["Отперт", "Заперт", "Открыто", "Закрыто", "Низкий", "Есть", "Тревога"])
    }

    func testCredentialsExcludedFromTopLevelAndNestedJSONWhileOtherFieldsSurvive() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "local_key", value: .string("example")),
            .init(code: "unlock_password", value: .number(1234)),
            .init(code: "custom", value: .string("example")),
            .init(code: "channels", value: .array([.object(["pin": .string("1234"), "value": .number(10)])])),
            .init(code: "payload", value: .string(#"{"accessToken":"example","status":"ready"}"#)),
            .init(code: "stream", value: .string("rtsp://user:example@camera.local/live")),
            .init(code: "key_tone", value: .bool(true))
        ], specifications: [.init(code: "custom", name: "Пароль")])
        XCTAssertEqual(rows.map(\.value), ["value = 10", "status = ready", "Скрыто", "Да"])
    }
}
