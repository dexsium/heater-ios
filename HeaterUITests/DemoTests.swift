import XCTest

final class DemoTests: XCTestCase {
    func testDemoOpensWhenTappingEitherSideOfButton() {
        let app = XCUIApplication()
        for side in [0, 1] {
            app.launchArguments = ["-ui-test-empty"]
            app.launch()
            let demo = app.buttons["openDemo"]
            let add = app.buttons["Добавить устройство"]
            XCTAssertTrue(demo.waitForExistence(timeout: 10))
            XCTAssertTrue(add.waitForExistence(timeout: 10))
            guard demo.exists, add.exists else { app.terminate(); continue }
            let buttonArea = add.frame
            let x = side == 0 ? buttonArea.minX + 16 : buttonArea.maxX - 16
            let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: x, dy: demo.frame.midY))
            point.tap()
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
        XCTAssertTrue(app.staticTexts["Работает"].exists)
        app.buttons["Все экраны демо"].tap()
        let target = app.buttons["Уведомления"]
        for _ in 0..<6 where !target.exists { app.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        guard target.exists else { return }
        target.tap()
        XCTAssertTrue(app.switches["Запуск подтверждён"].waitForExistence(timeout: 5))
    }

    func testDemoHiddenWhenDeviceExists() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Тестовый отопитель"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["openDemo"].exists)
    }

    func testCaptureDemoScreens() {
        let app = XCUIApplication()
        for page in 1...24 {
            app.launchArguments = ["-ui-test-empty", "-ui-demo-page", String(page)]
            app.launch()
            let demo = app.buttons["openDemo"]
            XCTAssertTrue(demo.waitForExistence(timeout: 10), "Не открывается экран \(page)")
            guard demo.exists else { app.terminate(); continue }
            demo.tap()
            XCTAssertTrue(app.staticTexts["demoBanner"].waitForExistence(timeout: 10))
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = String(format: "%02d-demo", page)
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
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

    func testDemoDashboardDoesNotMoveWhenItFits() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        app.buttons["openDemo"].tap()
        let marker = app.staticTexts["В помещении"]
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Остановить отопитель"].isHittable)
        let before = marker.frame.minY
        app.swipeUp()
        XCTAssertEqual(marker.frame.minY, before, accuracy: 1.0)
    }

    func testDashboardPreview() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty"]
        app.launch()
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
        demo.tap()
        XCTAssertTrue(app.staticTexts["demoBanner"].waitForExistence(timeout: 10))
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "dashboard-preview"
        capture.lifetime = .keepAlways
        add(capture)
    }

}
