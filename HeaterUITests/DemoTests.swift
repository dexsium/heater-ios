import XCTest

final class DemoTests: XCTestCase {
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
}
