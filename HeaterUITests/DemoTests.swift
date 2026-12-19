import XCTest

final class DemoTests: XCTestCase {
    func testUnavailableHeaterDoesNotLookRunning() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-offline"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        XCTAssertTrue(app.staticTexts["unknownHeaterState"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Остановить отопитель"].exists)
        XCTAssertFalse(app.buttons["Запустить отопитель"].exists)
    }
    func testDemoOpensWhenTappingEitherSideOfButton() {
        let app = XCUIApplication()
        for side in [0, 1] {
            app.launchArguments = ["-ui-test-empty"]
            app.launch()
            let demo = app.buttons["openDemo"]
            XCTAssertTrue(demo.waitForExistence(timeout: 10))
            guard demo.exists else { app.terminate(); continue }
            let x: CGFloat = side == 0 ? 0.1 : 0.9
            demo.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            XCTAssertTrue(app.staticTexts["demoBanner"].waitForExistence(timeout: 10), "Не сработало нажатие у края кнопки")
            app.terminate()
        }
    }

    func testDemoStartsAtDashboardAndOpensOtherScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        demo.tap()
        XCTAssertTrue(app.staticTexts["demoBanner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["В режиме ожидания"].exists)
        app.buttons["Все экраны демо"].tap()
        let target = app.buttons["Уведомления"]
        for _ in 0..<6 where !target.exists { app.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        guard target.exists else { return }
        target.tap()
        XCTAssertTrue(app.switches["Запуск подтверждён"].waitForExistence(timeout: 5))
    }

    func testDemoWithSavedDevice() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-offline"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        let demo = app.navigationBars.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "openDemo").count, 1)
        XCTAssertGreaterThan(demo.frame.midX, app.frame.midX)
        let devices = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        devices.name = "devices-with-demo"
        devices.lifetime = .keepAlways
        add(devices)
        demo.tap()
        XCTAssertTrue(app.staticTexts["demoBanner"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["controllerHumidity"].value as? String, "46,0 %")
        let sample = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        sample.name = "demo-with-sensor"
        sample.lifetime = .keepAlways
        add(sample)
        app.buttons["Назад"].tap()
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        device.tap()
        XCTAssertTrue(app.staticTexts["unknownHeaterState"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["controllerHumidity"].value as? String, "Нет данных")
    }

    func testCaptureDemoScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-demo-page", "1", "-ui-demo-gallery"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        let banner = app.buttons["demoBanner"]
        for page in 1...24 {
            if page > 1 { banner.tap() }
            let shown = NSPredicate(format: "value == %@", String(page))
            expectation(for: shown, evaluatedWith: banner)
            waitForExpectations(timeout: 12)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = String(format: "%02d-demo", page)
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }
    func testAdjustmentsOnlyAfterStart() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        app.buttons["openDemo"].tap()
        let plus = app.buttons["Увеличить"]
        let minus = app.buttons["Уменьшить"]
        let manual = app.buttons["По мощности"]
        let automatic = app.buttons["По температуре"]
        func assertLocked() {
            for button in [minus, plus, automatic, manual] {
                XCTAssertTrue(button.waitForExistence(timeout: 5))
                XCTAssertFalse(button.isEnabled)
            }
        }
        assertLocked()
        app.buttons["Запустить отопитель"].tap()
        assertLocked()
        app.buttons["Показать работу"].tap()
        XCTAssertTrue(automatic.isSelected)
        XCTAssertTrue(minus.isEnabled)
        XCTAssertFalse(plus.isEnabled) // 35 °C
        minus.tap()
        XCTAssertEqual(app.staticTexts["settingValue"].label, "34 °C")
        plus.tap()
        XCTAssertEqual(app.staticTexts["settingValue"].label, "35 °C")
        manual.tap()
        XCTAssertTrue(manual.isSelected)
        plus.tap()
        XCTAssertEqual(app.staticTexts["settingValue"].label, "H4")
        minus.tap()
        XCTAssertEqual(app.staticTexts["settingValue"].label, "H3")
        app.buttons["Остановить отопитель"].tap()
        assertLocked()
        app.buttons["Показать режим ожидания"].tap()
        assertLocked()
    }

    func testDemoPrimingToggle() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        app.buttons["openDemo"].tap()
        let priming = app.buttons["demoPriming"]
        XCTAssertTrue(priming.waitForExistence(timeout: 10))
        XCTAssertEqual(priming.value as? String, "Демо · выключена")
        priming.tap()
        XCTAssertEqual(priming.value as? String, "Демо · работает")
        priming.tap()
        XCTAssertEqual(priming.value as? String, "Демо · выключена")
    }

    func testFittingEmptyScreenDoesNotScroll() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        let heading = app.staticTexts["Добавьте отопитель"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        let before = heading.frame.minY
        app.swipeUp()
        XCTAssertEqual(heading.frame.minY, before, accuracy: 1.0)
    }

    func testDemoDashboardDoesNotMoveWhenItFits() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        app.buttons["openDemo"].tap()
        let marker = app.staticTexts["Штатный пульт"]
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Запустить отопитель"].isHittable)
        if app.scrollViews["adaptiveOverflowScroll"].exists {
            throw XCTSkip("Экран на этом устройстве не помещается и корректно использует прокрутку.")
        }
        let before = marker.frame.minY
        app.swipeUp()
        XCTAssertEqual(marker.frame.minY, before, accuracy: 1.0)
    }

    func testDashboardPreview() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-running", "-ui-mock-attach-climate"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        device.tap()
        let card = app.otherElements["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let value = NSPredicate(format: "value == %@", "126 °C")
        expectation(for: value, evaluatedWith: card)
        waitForExpectations(timeout: 10)
        let ambient = app.otherElements["ambientTemperatureCard"]
        XCTAssertTrue(ambient.exists)
        XCTAssertEqual(ambient.frame.minX, card.frame.minX, accuracy: 1)
        XCTAssertEqual(ambient.frame.maxX, card.frame.maxX, accuracy: 1)
        let left = app.descendants(matching: .any)["controllerTemperature"]
        let humidity = app.descendants(matching: .any)["controllerHumidity"]
        let right = app.descendants(matching: .any)["heaterAmbientTemperature"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertEqual(left.value as? String, "Нет данных")
        XCTAssertEqual(humidity.value as? String, "Нет данных")
        XCTAssertEqual(right.value as? String, "9 °C")
        XCTAssertLessThan(left.frame.midX, ambient.frame.midX)
        XCTAssertGreaterThan(humidity.frame.midX, ambient.frame.midX)
        XCTAssertGreaterThan(right.frame.midX, ambient.frame.midX)
        let before = ambient.frame
        let empty = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        empty.name = "dashboard-before-sensor"
        empty.lifetime = .keepAlways
        add(empty)

        // Connect only the simulated sensor. The app still has to discover it by polling.
        app.buttons["attachTestSensor"].tap()
        expectation(for: NSPredicate(format: "value == %@", "-3,4 °C"), evaluatedWith: left)
        waitForExpectations(timeout: 20)
        XCTAssertEqual(humidity.value as? String, "52,6 %")
        XCTAssertEqual(right.value as? String, "9 °C")
        XCTAssertEqual(ambient.frame.height, before.height, accuracy: 1)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "dashboard-preview"
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testControllerStillVisibleWhenHeaterIsStale() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-stale", "-ui-mock-climate"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        device.tap()
        let left = app.descendants(matching: .any)["controllerTemperature"]
        expectation(for: NSPredicate(format: "value == %@", "-3,4 °C"), evaluatedWith: left)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(app.descendants(matching: .any)["controllerHumidity"].value as? String, "52,6 %")
        XCTAssertEqual(app.descendants(matching: .any)["heaterAmbientTemperature"].value as? String, "Нет данных")
    }

    func testFixtureCaseTemperatureMatchesDiagnostics() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-running"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        let card = app.otherElements["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "value == %@", "126 °C"), evaluatedWith: card)
        waitForExpectations(timeout: 10)
        app.buttons["Настройки"].tap()
        app.buttons["Диагностика"].tap()
        let row = app.descendants(matching: .any)["diagnosticsHeatExchanger"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "value == %@", "126 °C"), evaluatedWith: row)
        waitForExpectations(timeout: 20)
    }

    func testFixtureStaleCaseTemperatureIsUnavailable() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-stale"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        let card = app.otherElements["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(card.value as? String, "Нет данных")
    }

    func testFixtureCaseTemperatureUpdatesAfterRecovery() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-recovers", "-ui-mock-running"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        let card = app.otherElements["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(card.value as? String, "Нет данных")
        expectation(for: NSPredicate(format: "value == %@", "126 °C"), evaluatedWith: card)
        waitForExpectations(timeout: 25)
    }

    func testHeatExchangerRemainsVisibleWithLargeText() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-mock-running",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 10)); device.tap()
        let card = app.otherElements["heatExchangerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "value == %@", "126 °C"), evaluatedWith: card)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(card.isHittable)
        XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
    }

}
