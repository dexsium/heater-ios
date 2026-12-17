import XCTest

final class DashboardTests: XCTestCase {
    func testRealDashboardStatesWithFixture() {
        let app = XCUIApplication()
        let scenarios: [([String], String, String)] = [
            ([], "Выключен", "21-actual-off"),
            (["-ui-mock-running"], "Работает", "10-actual-running"),
            (["-ui-mock-running", "-ui-mock-power-mode"], "Работает", "22-actual-power"),
            (["-ui-mock-starting"], "Запуск", "11-actual-starting"),
            (["-ui-mock-cooling"], "Охлаждение", "12-actual-cooling"),
            (["-ui-mock-stale"], "Нет ответа отопителя", "20-actual-stale"),
            (["-ui-mock-offline"], "Модуль недоступен", "20-actual-offline")
        ]
        for (arguments, expected, name) in scenarios {
            app.launchArguments = ["-ui-test-device", "-ui-mock-api"] + arguments
            app.launch()
            let device = app.staticTexts["Тестовый отопитель"]
            XCTAssertTrue(device.waitForExistence(timeout: 10))
            guard device.exists else { app.terminate(); continue }
            device.tap()
            XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 10), name)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            app.terminate()
        }
    }
}
