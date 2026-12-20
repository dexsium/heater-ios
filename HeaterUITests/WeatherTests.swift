import XCTest

final class WeatherTests: XCTestCase {
    private func openDashboard(_ args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api", "-ui-weather-test"] + args
        app.launch()
        let name = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        XCTAssertTrue(app.buttons["dashboardWeather"].waitForExistence(timeout: 12))
        return app
    }

    private func selectOmsk(_ app: XCUIApplication) {
        app.buttons["dashboardWeather"].tap()
        let city = app.buttons["weatherChooseCity"]
        XCTAssertTrue(city.waitForExistence(timeout: 10))
        city.tap()
        let input = app.searchFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Омск")
        let result = app.buttons["weatherCityResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
    }

    func testCityAndHistoryAreIndependent() {
        let app = openDashboard()
        let badge = app.buttons["dashboardWeather"]
        let dial = app.buttons["openMeasurementHistory"]
        XCTAssertTrue(dial.waitForExistence(timeout: 10))
        XCTAssertEqual(badge.frame.midX, dial.frame.midX, accuracy: 1)
        XCTAssertLessThanOrEqual(badge.frame.maxY, dial.frame.minY)
        selectOmsk(app)
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        XCTAssertTrue(badge.wait(for: \.label, toEqual: "На улице · Омск", timeout: 6))
        XCTAssertTrue((badge.value as? String)?.contains("−17 °C") == true)
        XCTAssertEqual(badge.frame.midX, dial.frame.midX, accuracy: 1)
        dial.tap()
        XCTAssertTrue(app.buttons["historyBack"].waitForExistence(timeout: 12))
    }

    func testOfflineWeatherDoesNotBlockHeater() {
        let app = openDashboard(["-ui-weather-offline", "-ui-mock-running"])
        selectOmsk(app)
        let badge = app.buttons["dashboardWeather"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        XCTAssertTrue((badge.value as? String)?.contains("Погода недоступна") == true)
        let stop = app.buttons["Остановить отопитель"]
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        XCTAssertTrue(stop.isEnabled)
        badge.tap()
        XCTAssertTrue(app.buttons["Повторить запрос"].waitForExistence(timeout: 10))
    }
}
