import XCTest

final class SetupTests: XCTestCase {
    func testHotspotConnectionAutomaticallyChecksModule() {
        let app = app(extra: ["-ui-mock-hotspot"])
        app.buttons["Добавить устройство"].tap()
        app.buttons["Подключиться к Diesel-Pilot"].tap()
        XCTAssertTrue(app.staticTexts["Модуль найден"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Подключиться"].exists)
    }
    private func app(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-mock-api"] + extra
        app.launch()
        return app
    }
    func testAddingDeviceWithFixture() {
        let app = app()
        app.buttons["Добавить устройство"].tap()
        app.buttons["Проверить модуль"].tap()
        let connect = app.buttons["Подключиться"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        let network = app.buttons["Garage"]
        XCTAssertTrue(network.waitForExistence(timeout: 10)); network.tap()
        XCTAssertEqual(app.textFields["Имя сети Wi‑Fi"].value as? String, "Garage")
        let password = app.secureTextFields["Пароль"]
        password.tap(); password.typeText("correct-password")
        app.buttons["Передать настройки"].tap()
        let check = app.buttons["Проверить подключение"]
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        check.tap()
        let later = app.buttons["Привязать отопитель позже"]
        XCTAssertTrue(later.waitForExistence(timeout: 10)); later.tap()
        let save = app.buttons["Сохранить только для домашней сети"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Начать привязку"].exists)
        save.tap()
        XCTAssertTrue(app.staticTexts["Отопитель"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["openDemo"].exists)
    }
    func testSearchWithoutModule() {
        let app = app(extra: ["-ui-mock-no-module"])
        app.buttons["Добавить устройство"].tap()
        app.buttons["Проверить модуль"].tap()
        XCTAssertTrue(app.staticTexts["Модуль не найден"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Повторить поиск"].exists)
    }
    func testWrongPasswordKeepsNetworkNameForRetry() {
        let app = app()
        app.buttons["Добавить устройство"].tap()
        app.buttons["Проверить модуль"].tap()
        let connect = app.buttons["Подключиться"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        let ssid = app.textFields["Имя сети Wi‑Fi"]
        ssid.tap(); ssid.typeText("Garage")
        let password = app.secureTextFields["Пароль"]
        password.tap(); password.typeText("wrong-password")
        app.buttons["Передать настройки"].tap()
        let check = app.buttons["Проверить подключение"]
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        check.tap()
        XCTAssertTrue(app.staticTexts["Модуль пока не подключён к домашней сети."].waitForExistence(timeout: 10))
        app.buttons["Изменить параметры сети"].tap()
        XCTAssertEqual(app.textFields["Имя сети Wi‑Fi"].value as? String, "Garage")
    }
    func testPairingTimeoutDoesNotAddDevice() {
        let app = app(extra: ["-ui-mock-already-network", "-ui-mock-pair-timeout"])
        app.buttons["Добавить устройство"].tap()
        app.buttons["Проверить модуль"].tap()
        let connect = app.buttons["Подключиться"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        app.buttons["Начать привязку"].tap()
        XCTAssertTrue(app.staticTexts["Нет актуального ответа отопителя. Проверьте радиосвязь и расширение прошивки."].waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["Сохранить только для домашней сети"].exists)
    }
    func testCancelPairingReturnsToInstructions() {
        let app = app(extra: ["-ui-mock-already-network", "-ui-mock-pair-timeout"])
        app.buttons["Добавить устройство"].tap()
        app.buttons["Проверить модуль"].tap()
        let connect = app.buttons["Подключиться"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        app.buttons["Начать привязку"].tap()
        let cancel = app.buttons["Отменить привязку"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(app.buttons["Начать привязку"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Сохранить только для домашней сети"].exists)
    }

}
