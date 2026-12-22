import XCTest

final class SetupTests: XCTestCase {
    private func openModuleSetup(_ app: XCUIApplication) {
        app.buttons["Добавить устройство"].tap()
        XCTAssertTrue(app.buttons["Добавить отопитель"].waitForExistence(timeout: 5))
        app.buttons["Подключить модуль"].tap()
    }

    func testAddingHeaterRequiresKnownModuleAndDoesNotRunSetup() {
        let app = app(extra: ["-ui-test-device"])
        app.buttons["Добавить устройство"].tap()
        app.buttons["Добавить отопитель"].tap()
        let module = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pairModule-'")).firstMatch
        XCTAssertTrue(module.waitForExistence(timeout: 5))
        module.tap()
        XCTAssertTrue(app.buttons["Проверить ещё раз"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Начать привязку"].exists)
        XCTAssertFalse(app.buttons["Проверить модуль"].exists)
    }

    func testHotspotConnectionAutomaticallyChecksModule() {
        let app = app(extra: ["-ui-mock-hotspot"])
        openModuleSetup(app)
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
    func testChangeWiFiOffersNetworksAndChecksStation() {
        let app = app(extra: ["-ui-test-device"])
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        app.buttons["Настройки"].tap()
        app.buttons["Подключение"].tap()
        app.buttons["Сменить сеть"].tap()
        let garage = app.buttons["Garage"]
        XCTAssertTrue(garage.waitForExistence(timeout: 10)); garage.tap()
        XCTAssertEqual(app.textFields["Имя сети Wi‑Fi"].value as? String, "Garage")
        let password = app.secureTextFields["Пароль"]
        password.tap(); password.typeText("correct-password")
        let send = app.buttons["Передать настройки"]
        if !send.isHittable { app.swipeUp() }
        send.tap()
        let address = app.textFields["IP или имя .local"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap(); address.typeText("192.168.1.25")
        app.buttons["Проверить адрес"].tap()
        XCTAssertTrue(app.buttons["Это мой модуль — сохранить адрес"].waitForExistence(timeout: 10))
    }
    func testAddingDeviceWithFixture() {
        let app = app()
        openModuleSetup(app)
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
        XCTAssertTrue(app.navigationBars.buttons["openDemo"].waitForExistence(timeout: 5))
    }
    func testSearchWithoutModule() {
        let app = app(extra: ["-ui-mock-no-module"])
        openModuleSetup(app)
        app.buttons["Проверить модуль"].tap()
        XCTAssertTrue(app.staticTexts["Модуль не найден"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Повторить поиск"].exists)
    }
    func testWrongPasswordKeepsNetworkNameForRetry() {
        let app = app()
        openModuleSetup(app)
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
        XCTAssertTrue(app.staticTexts["Не прошла авторизация Wi‑Fi. Проверьте пароль и режим защиты роутера."].waitForExistence(timeout: 10))
        app.buttons["Изменить параметры сети"].tap()
        XCTAssertEqual(app.textFields["Имя сети Wi‑Fi"].value as? String, "Garage")
    }
    func testPairingTimeoutDoesNotAddDevice() {
        let app = app(extra: ["-ui-mock-already-network", "-ui-mock-pair-timeout"])
        openModuleSetup(app)
        app.buttons["Проверить модуль"].tap()
        let connect = app.buttons["Подключиться"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        app.buttons["Начать привязку"].tap()
        XCTAssertTrue(app.staticTexts["Отопитель не подтвердил привязку. Проверьте режим привязки и повторите попытку рядом с отопителем."].waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["Сохранить только для домашней сети"].exists)
    }
    func testCancelPairingReturnsToInstructions() {
        let app = app(extra: ["-ui-mock-already-network", "-ui-mock-pair-timeout"])
        openModuleSetup(app)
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
