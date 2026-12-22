import XCTest
@testable import Heater

final class SmartLifeSensorTests: XCTestCase {
    private func reading(_ code: String, _ metadata: String) -> SmartLifeSpecification {
        .init(code: code, type: "Integer", values: metadata)
    }

    func testConfirmationAcceptsNumericStringsButRejectsDuplicates() {
        let change = SmartLifePlugCommand(code: "temp_correction", value: .number(-5))
        let matching = SmartLifeStatus(code: "temp_correction", value: .string("-5"))
        XCTAssertTrue(SmartLifeSensorState.confirms(change, in: [matching]))
        XCTAssertFalse(SmartLifeSensorState.confirms(change, in: [matching, matching]))
        XCTAssertFalse(SmartLifeSensorState.confirms(change, in: [.init(code: "temp_correction", value: .number(5))]))
    }

    func testOnlySensorCategoriesUseThisScreen() {
        func sensor(_ category: String) -> Bool {
            SmartLifeDevice(id: "fixture", name: "Датчик", category: category, online: true,
                            productName: nil, status: []).isClimateSensor
        }
        XCTAssertTrue(sensor("wsdcg"))
        XCTAssertTrue(sensor("WSDCGQ"))
        XCTAssertFalse(sensor("wk"))
        XCTAssertFalse(sensor("cz"))
    }

    func testIndependentScalesSignedValuesAndBattery() {
        let schema = SmartLifePlugSchema(status: [
            reading("va_temperature", #"{"unit":"℃","scale":1}"#),
            reading("va_humidity", #"{"unit":"%RH","scale":"1"}"#),
            reading("battery_percentage", #"{"scale":0,"unit":"%"}"#)
        ], functions: [])
        var state = SmartLifeSensorState(values: [
            .init(code: "va_temperature", value: .number(49)),
            .init(code: "va_humidity", value: .string("418")),
            .init(code: "battery_percentage", value: .number(25))
        ], schema: schema)
        XCTAssertEqual(state.temperature, 4.9)
        XCTAssertEqual(state.humidity, 41.8)
        XCTAssertEqual(state.batteryText, "25 %")
        XCTAssertTrue(state.settings.isEmpty)
        state.values[0] = .init(code: "va_temperature", value: .number(-35))
        state.values[1] = .init(code: "va_humidity", value: .number(0))
        XCTAssertEqual(state.temperature, -3.5)
        XCTAssertEqual(state.humidity, 0)
    }

    func testFahrenheitAndBatteryLevelDoNotMasqueradeAsPercentages() {
        let state = SmartLifeSensorState(values: [
            .init(code: "temp_current_f", value: .number(680)),
            .init(code: "battery_value", value: .number(30)),
            .init(code: "battery_state", value: .string("low"))
        ], schema: .init(status: [
            reading("temp_current_f", #"{"scale":1}"#),
            reading("battery_value", #"{"scale":0,"unit":""}"#)
        ], functions: []))
        XCTAssertEqual(state.temperature, 20)
        XCTAssertNil(state.humidity)
        XCTAssertNil(state.battery)
        XCTAssertEqual(state.batteryText, "Низкий")
    }

    func testNoGuessingWhenSchemaIsMissingOrInvalid() {
        var state = SmartLifeSensorState(values: [
            .init(code: "va_temperature", value: .number(49)),
            .init(code: "va_humidity", value: .number(1001))
        ])
        XCTAssertNil(state.temperature)
        XCTAssertNil(state.humidity)
        state.schema = .init(status: [
            reading("va_temperature", #"{"scale":1,"unit":"V"}"#),
            reading("va_humidity", #"{"scale":1}"#)
        ], functions: [])
        XCTAssertNil(state.temperature)
        XCTAssertNil(state.humidity)
        let spec = reading("va_temperature", #"{"scale":1}"#)
        state.schema = .init(status: [spec, spec], functions: [])
        XCTAssertNil(state.temperature)
        state.schema = .init(status: [spec], functions: [])
        state.values.append(.init(code: "va_temperature", value: .number(50)))
        XCTAssertNil(state.temperature)
    }

    func testSelectedOptionsAreExplicitAndTranslated() throws {
        let unit = SmartLifeSpecification(code: "temp_unit_convert", name: "温标切换", type: "Enum",
                                          values: #"{"range":["c","f","custom","f"]}"#)
        let alarm = SmartLifeSpecification(code: "alarm_switch", type: "Boolean")
        let state = SmartLifeSensorState(values: [.init(code: unit.code, value: .string("c")),
                                                   .init(code: alarm.code, value: .bool(false))],
                                         schema: .init(status: [unit, alarm], functions: [unit, alarm]))
        let first = try XCTUnwrap(state.settings.first)
        XCTAssertEqual(first.title, "Единицы температуры")
        XCTAssertEqual(first.text, "°C")
        XCTAssertEqual(first.options.map(\.title), ["°C", "°F"])
        XCTAssertEqual(state.settings.last?.options.map(\.title), ["Вкл.", "Выкл."])
        XCTAssertNil(state.command(for: unit.code, value: .string("c")))
        XCTAssertNil(state.command(for: unit.code, value: .string("custom")))
        XCTAssertEqual(state.command(for: unit.code, value: .string("f"))?.value, .string("f"))
        XCTAssertEqual(state.command(for: alarm.code, value: .bool(true))?.value, .bool(true))
        XCTAssertNil(state.command(for: alarm.code, value: .bool(false)))
    }

    func testRussianInputEnforcesStepScaleAndBounds() throws {
        let spec = reading("temp_correction", #"{"scale":1,"min":-20,"max":20,"step":5,"unit":"℃"}"#)
        let state = SmartLifeSensorState(values: [.init(code: spec.code, value: .number(-5))],
                                         schema: .init(status: [spec], functions: [spec]))
        let range = try XCTUnwrap(state.settings.first?.numeric)
        XCTAssertEqual(range.value(range.input), .number(-5))
        XCTAssertEqual(range.value("−1,5"), .number(-15))
        XCTAssertEqual(range.value(" 1.5 "), .number(15))
        XCTAssertEqual(range.value("-2"), .number(-20))
        for invalid in ["2,5", "1,3", "0,05", "1e1", "nan", "-", "."] {
            XCTAssertNil(range.value(invalid))
        }
        XCTAssertNil(state.command(for: spec.code, value: .number(-5)))
        XCTAssertNil(state.command(for: spec.code, value: .number(12)))
        XCTAssertNil(state.command(for: spec.code, value: .string("10")))
        XCTAssertEqual(state.command(for: spec.code, value: .number(10))?.value, .number(10))
    }

    func testIntervalsAndReadOnlyFallbacks() throws {
        let spec = reading("hum_periodic_report", #"{"scale":0,"min":1,"max":60,"step":1,"unit":"min"}"#)
        let values = [SmartLifeStatus(code: spec.code, value: .number(20))]
        var state = SmartLifeSensorState(values: values, schema: .init(status: [spec], functions: [spec]))
        XCTAssertEqual(state.settings.first?.text, "20 мин")
        XCTAssertEqual(state.command(for: spec.code, value: .number(5))?.value, .number(5))
        for functions in [[], [spec, spec], [reading(spec.code, #"{"min":0,"max":60,"step":0}"#)]] {
            state.schema = .init(status: [spec], functions: functions)
            XCTAssertFalse(try XCTUnwrap(state.settings.first).editable)
            XCTAssertNil(state.command(for: spec.code, value: .number(5)))
        }
    }

    func testUnrecognisedPropertiesCannotExposePrivateFieldsOrAcceptCommands() throws {
        let custom = SmartLifeSpecification(code: "custom", name: "未知", type: "Boolean")
        let state = SmartLifeSensorState(values: [
            .init(code: "custom", value: .bool(true)),
            .init(code: "temp_alarm", value: .string("upperalarm")),
            .init(code: "status", value: .string("unsupported")),
            .init(code: "payload", value: .array([.number(5)])),
            .init(code: "access_token", value: .number(1))
        ], schema: .init(status: [custom], functions: [custom]))
        XCTAssertEqual(state.settings.map(\.code), ["custom", "temp_alarm", "status"])
        XCTAssertEqual(state.settings[0].title, "Параметр 1")
        XCTAssertEqual(state.settings[1].text, "Выше порога")
        XCTAssertEqual(state.settings[2].text, "Неизвестное значение")
        XCTAssertFalse(state.settings.contains(where: \.editable))
        XCTAssertNil(state.command(for: custom.code, value: .bool(false)))
        XCTAssertFalse(state.schema.allowsSensor(.init(code: "switch_1", value: .bool(true))))
    }
}
