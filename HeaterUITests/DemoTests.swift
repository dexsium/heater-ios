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
        XCTAssertTrue(app.buttons["Уведомления"].waitForExistence(timeout: 5))
        app.buttons["Уведомления"].tap()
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
