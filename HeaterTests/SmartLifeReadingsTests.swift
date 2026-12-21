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
        XCTAssertEqual(SmartLifeReadings.rows(status: status).map(\.value), ["Выкл.", "0", "Белый, —, Число — −1,25"])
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
        XCTAssertEqual(rows[3].title, "Пользовательский режим")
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
        XCTAssertEqual(rows.map(\.value), ["Значение — 10", "Состояние — Готово", "Скрыто", "Да"])
    }

    func testSocketFieldsHaveRussianLabelsWithStandardAndVendorCodes() {
        let cases: [(String, String, SmartLifeValue, String, String)] = [
            ("voltage_coe", "电压校准系数", .number(100), "Коэффициент калибровки напряжения", "100"),
            ("electric_coe", "电流校准系数", .number(200), "Коэффициент калибровки тока", "200"),
            ("power_coe", "功率校准系数", .number(300), "Коэффициент калибровки мощности", "300"),
            ("electricity_coe", "电量校准系数", .number(400), "Коэффициент калибровки энергии", "400"),
            ("relay_status", "上电状态", .string("last"), "После восстановления питания", "Восстановить прежнее состояние"),
            ("overcharge_switch", "过充保护", .bool(true), "Защита от перезаряда", "Вкл."),
            ("light_mode", "指示灯状态设置", .string("relay"), "Режим индикатора", "Горит при включённом реле"),
            ("cycle_time", "循环定时", .string(""), "Циклический таймер", "—"),
            ("random_time", "随机定时", .null, "Случайный таймер", "—"),
            ("switch_inching", "点动开关", .string("AAA8"), "Автоотключение после включения", "Выкл.")
        ]
        for (code, chinese, value, title, display) in cases {
            let standard = SmartLifeReadings.rows(status: [.init(code: code, value: value)])
            let vendor = SmartLifeReadings.rows(status: [.init(code: "vendor", value: value)],
                                                specifications: [.init(code: "vendor", name: " \(chinese) ")])
            for row in [standard.first, vendor.first] {
                XCTAssertEqual(row?.title, title, code)
                XCTAssertEqual(row?.value, display, code)
            }
            XCTAssertEqual(vendor.first?.id, "vendor#0")
        }
    }

    func testSocketModesAndTimersKeepRelayAndAutoOffIndependent() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "switch_1", value: .bool(true)),
            .init(code: "switch_inching", value: .string("AAEs")),
            .init(code: "switch_inching", value: .string("AQEs")),
            .init(code: "switch_inching", value: .string("bad?")),
            .init(code: "switch_inching", value: .string("AA==")),
            .init(code: "light_mode", value: .string("none")),
            .init(code: "light_mode", value: .string("pos")),
            .init(code: "presence_state", value: .string("none")),
            .init(code: "relay_status", value: .string("power_on")),
            .init(code: "relay_status", value: .string("memory")),
            .init(code: "light_mode_2", value: .string("relay"))
        ])
        XCTAssertEqual(rows.map(\.value), [
            "Вкл.", "Выкл.", "Через 5 мин", "Неизвестный формат таймера", "Неизвестный формат таймера",
            "Всегда выключен", "Горит при выключенном реле", "Нет", "Включить", "Восстановить прежнее состояние",
            "Горит при включённом реле"
        ])
    }

    func testModelTranslationDoesNotRenameImportedDevices() {
        let plug = SmartLifeDevice(id: "test", name: "Розетка на кухне", category: "cz",
                                   online: true, productName: "Smart Plug", status: [])
        XCTAssertEqual(plug.displayName, "Розетка на кухне")
        XCTAssertEqual(plug.displayProductName, "Умная розетка")
        XCTAssertEqual(plug.productName, "Smart Plug")
        XCTAssertEqual(plug.displayCategory, "Розетка")
        XCTAssertEqual(plug.category, "cz")
        let cached = SmartLifeDevice(id: "other", name: "智能插座", category: "cz",
                                     online: nil, productName: "智能插座", status: [])
        XCTAssertEqual(cached.displayName, "Умная розетка")
        XCTAssertEqual(cached.name, "智能插座")
        XCTAssertEqual(SmartLifeRussian.product("智能插座 V2"), "Умная розетка V2")
        XCTAssertNil(SmartLifeRussian.product("未识别"))
    }

    func testLocalizedUnitsFallbackAndNestedValues() {
        let rows = SmartLifeReadings.rows(status: [
            .init(code: "add_ele", value: .number(125)),
            .init(code: "cur_voltage", value: .number(2300)),
            .init(code: "vendor", value: .number(0)),
            .init(code: "other", value: .string("私有模式")),
            .init(code: "payload", value: .string(#"{"密钥":"example","状态":"正常"}"#)),
            .init(code: "lock", value: .string("example")),
            .init(code: "add_ele_other", value: .number(125))
        ], specifications: [
            .init(code: "add_ele", values: #"{"scale":3}"#),
            .init(code: "cur_voltage", values: #"{"unit":"伏","scale":1}"#),
            .init(code: "vendor", name: "自定义", values: #"{"unit":"未知"}"#),
            .init(code: "lock", name: "密码"),
            .init(code: "add_ele_other", name: "增加电量")
        ])
        XCTAssertEqual(rows.map(\.value), ["0,125 кВт·ч", "230 В", "0 (единица неизвестна)",
                                           "Значение без перевода", "Состояние — Норма", "125"])
        XCTAssertTrue(rows.allSatisfy { !SmartLifeRussian.hasHan($0.title + $0.value) })
        XCTAssertEqual(rows[2].title, "Параметр 3")
    }
}
