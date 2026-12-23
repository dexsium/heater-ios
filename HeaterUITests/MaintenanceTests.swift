import XCTest

final class MaintenanceTests: XCTestCase {
    private func checkAppVersion(in app: XCUIApplication) {
        let version = app.staticTexts["appVersion"]
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        XCTAssertNotNil(version.label.range(
            of: #"^Версия приложения [0-9]+\.[0-9]+\.[0-9]+ · сборка [0-9]+(\.[0-9]+)*$"#,
            options: .regularExpression))
        XCTAssertTrue(app.frame.contains(version.frame))
    }

    func testDeviceCardOpensFromGapAndPadding() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api"]
        app.launch()
        let name = app.staticTexts["Тестовый отопитель"]
        let temperature = app.staticTexts["9°C"]
        let settings = app.buttons["Настройки"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        XCTAssertTrue(temperature.waitForExistence(timeout: 10))

        // Target the empty space, not the centre of either text element.
        let gap = temperature.frame.minX - name.frame.maxX
        XCTAssertGreaterThan(gap, 0)
        name.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: gap / 2, dy: 0)).tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        app.buttons["Назад"].tap()

        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -7)).tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
    }

    func testNoticeBellOpensAndDismisses() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api"]
        app.launch()
        let button = app.buttons["inboxBell"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        let done = app.buttons["Готово"]
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        capture("10-inbox")
        done.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 8))
    }

    func testBlockedUpdateCanRecoverWithoutStartingInstallation() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-ota-fixture", "-ui-ota-reset", "-ui-ota-blocked"]
        app.launch()
        let badge = app.buttons["firmwareBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        badge.tap()
        let install = app.buttons["Установить обновление"]
        let restore = app.buttons["Восстановить управление"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        XCTAssertTrue(install.exists)
        XCTAssertFalse(install.isEnabled)
        capture("09-ota-blocked")
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 8))
        XCTAssertTrue(install.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Передача прошивки на пульт"].exists)
        install.tap()
        XCTAssertTrue(app.alerts.buttons["Отмена"].waitForExistence(timeout: 5))
        app.alerts.buttons["Отмена"].tap()
    }

    func testUpdateSurvivesQuitAndShowsDeviceResultOnce() {
        checkUpdateAfterQuit(failed: false)
    }

    func testUpdateFailureAfterQuit() {
        checkUpdateAfterQuit(failed: true)
    }

    private func checkUpdateAfterQuit(failed: Bool) {
        let app = XCUIApplication()
        let arguments = ["-ui-test-device", "-ui-mock-api", "-ui-ota-fixture"]
        app.launchArguments = arguments + ["-ui-ota-reset"]
        app.launch()
        let badge = app.buttons["firmwareBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        if !failed { capture("07-device-update") }
        badge.tap()
        let install = app.buttons["Установить обновление"]
        XCTAssertTrue(install.waitForExistence(timeout: 10))
        install.tap()
        let confirmation = app.alerts.buttons["Установить"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 7))
        confirmation.tap()
        XCTAssertTrue(app.staticTexts["Передача прошивки на пульт"].waitForExistence(timeout: 10))
        if !failed { capture("08-device-progress") }
        app.terminate()
        if !failed {
            app.launchArguments = arguments + ["-ui-ota-advanced"]
            app.launch()
            XCTAssertTrue(app.staticTexts["resumedFirmwareTitle"].waitForExistence(timeout: 15))
            let ring = app.descendants(matching: .any)["firmwareDial"]
            XCTAssertTrue(ring.waitForExistence(timeout: 7))
            XCTAssertTrue(ring.label.contains("73"))
            capture("11-device-resumed")
            expectation(for: NSPredicate(format: "label CONTAINS %@", "82"), evaluatedWith: ring)
            waitForExpectations(timeout: 30)
            capture("12-device-live-progress")
            app.buttons["Свернуть"].tap()
            XCTAssertTrue(badge.waitForExistence(timeout: 8))
            XCTAssertTrue(badge.label.contains("82"))
            app.terminate()
            app.launchArguments = arguments + ["-ui-ota-reboot"]
            app.launch()
            XCTAssertTrue(app.staticTexts["restartElapsed"].waitForExistence(timeout: 15))
            XCTAssertTrue(ring.waitForExistence(timeout: 5))
            XCTAssertTrue(ring.label.contains("Перезапуск"))
            XCTAssertFalse(ring.label.contains("100"))
            XCTAssertFalse(app.staticTexts["firmwareResultTitle"].exists)
            capture("13-device-restarting")
            app.terminate()
        }
        app.launchArguments = arguments + [failed ? "-ui-ota-failed" : "-ui-ota-complete"]
        app.launch()
        let title = app.staticTexts["firmwareResultTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertEqual(title.label, failed ? "Не удалось обновить пульт" : "Обновление завершено")
        XCTAssertEqual(app.descendants(matching: .any)["firmwareDial"].label.contains("100"), !failed)
        XCTAssertTrue(app.staticTexts["Тестовый отопитель"].exists)
        if failed {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "потерял связь")).firstMatch.exists)
        }
        capture(failed ? "10-device-failed" : "09-device-complete")
        app.buttons["Понятно"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Тестовый отопитель"].waitForExistence(timeout: 15))
        XCTAssertFalse(title.waitForExistence(timeout: 3))
    }

    func testDemoFirmwareInstallAndConfirmation() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-demo-page", "19"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        checkAppVersion(in: app)
        capture("app-version-empty")
        demo.tap()
        let link = app.buttons["Обновление прошивки"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let install = app.buttons["Установить обновление"]
        XCTAssertTrue(install.waitForExistence(timeout: 10))
        capture("05-ota-offer")
        install.tap()
        let cancel = app.alerts.buttons["Отмена"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        install.tap()
        let confirm = app.alerts.buttons["Установить"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Обновление завершено"].waitForExistence(timeout: 22))
        XCTAssertFalse(install.exists)
        capture("06-ota-installed")
    }

    func testDemoResetIsIsolated() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-demo-page", "19"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        let reset = app.buttons["Полный сброс"]
        XCTAssertTrue(reset.waitForExistence(timeout: 10))
        reset.tap()
        let confirm = app.alerts.buttons["Сбросить демоустройство"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertTrue(app.alerts.buttons["Отмена"].exists)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Добавьте устройство"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["demoBanner"].exists)
    }

    func testPullAndCancelReset() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-manual-refresh"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 15))
        checkAppVersion(in: app)
        capture("app-version-device")
        device.tap()
        let card = app.descendants(matching: .any)["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "value == %@", "126 °C"), evaluatedWith: card)
        waitForExpectations(timeout: 10)
        capture("01-dashboard-before-refresh")
        // The weather and history buttons move with the available height.
        // Pull from the reading itself, clear of those controls on every phone.
        XCTAssertTrue(card.isHittable)
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: min(260, app.frame.height * 0.36)))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        expectation(for: NSPredicate(format: "value == %@", "87 °C"), evaluatedWith: card)
        waitForExpectations(timeout: 12)
        capture("02-dashboard-after-refresh")
        app.buttons["Настройки"].tap()
        let service = app.buttons["Обслуживание"]
        XCTAssertTrue(service.waitForExistence(timeout: 10))
        if !service.isHittable { app.swipeUp() }
        service.tap()
        let reset = app.buttons["factoryReset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 10))
        reset.tap()
        let erase = app.alerts.buttons["Стереть настройки и отвязать"]
        XCTAssertTrue(erase.waitForExistence(timeout: 10))
        let cancel = app.alerts.buttons["Отмена"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        capture("03-reset-confirmation")
        cancel.tap()
        XCTAssertTrue(erase.waitForNonExistence(timeout: 5))
        XCTAssertTrue(reset.isEnabled)
        XCTAssertTrue(app.buttons["Удалить из приложения"].isEnabled)
        capture("04-maintenance-after-cancel")
    }

    func testControllerHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-history-screenshot"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        let dial = app.buttons["openMeasurementHistory"]
        XCTAssertTrue(dial.waitForExistence(timeout: 12))
        XCTAssertEqual(dial.label, "Наш пульт. История измерений")
        XCTAssertFalse(app.buttons["Увеличить"].isEnabled)
        capture("dial-10")
        dial.tap()
        let reading = app.descendants(matching: .any)["historyReading"]
        let temperature = app.descendants(matching: .any)["temperatureChart"]
        let humidity = app.descendants(matching: .any)["humidityChart"]
        let next = app.buttons["nextDay"]
        let previous = app.buttons["previousDay"]
        XCTAssertTrue(reading.waitForExistence(timeout: 10))
        XCTAssertFalse(next.isEnabled)
        capture("history-today")
        let initial = reading.value as? String
        temperature.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.40)).tap()
        XCTAssertNotEqual(reading.value as? String, initial)
        let time = String((reading.value as? String ?? "").prefix(5))
        XCTAssertEqual(String((humidity.value as? String ?? "").prefix(5)), time)
        capture("history-selected")
        let from = humidity.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4))
        from.press(forDuration: 0.1, thenDragTo: humidity.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.4)))
        XCTAssertNotEqual(String((reading.value as? String ?? "").prefix(5)), time)
        previous.tap()
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isEnabled)
        XCTAssertNotEqual(reading.value as? String, initial)
        capture("history-gap")
        next.tap()
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertEqual(reading.value as? String, initial)
        for _ in 0..<7 { previous.tap() }
        XCTAssertTrue(app.staticTexts["historyEmpty"].waitForExistence(timeout: 5))
        capture("history-empty")
        app.buttons["historyBack"].tap()
        XCTAssertTrue(app.buttons["openMeasurementHistory"].waitForExistence(timeout: 6))
        for number in ["22", "30", "-5"] {
            app.buttons["attachTestSensor"].tap()
            expectation(for: NSPredicate(format: "value BEGINSWITH %@", number), evaluatedWith: dial)
            waitForExpectations(timeout: 8)
            capture("dial-" + number)
        }
        app.buttons["Запустить отопитель"].press(forDuration: 3.3)
        XCTAssertTrue(app.buttons["Показать работу"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Увеличить"].isEnabled)
        capture("dial-starting")
        app.buttons["Показать работу"].tap()
        XCTAssertTrue(app.buttons["Остановить отопитель"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Уменьшить"].isEnabled)
        capture("dial-running")
        app.buttons["Остановить отопитель"].press(forDuration: 3.3)
        XCTAssertTrue(app.buttons["Показать режим ожидания"].waitForExistence(timeout: 5))
        capture("dial-purge")
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
