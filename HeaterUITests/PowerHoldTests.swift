import XCTest

final class PowerHoldTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testDemoHoldAndCancel() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-empty", "-ui-mock-api", "-ui-preview-dashboard"]
        app.launch()
        let start = app.buttons["Запустить отопитель"]
        let starting = app.buttons["Показать работу"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        capture("hold-demo-idle")

        start.tap()
        XCTAssertTrue(start.exists)
        // Separate presses must never add up to a completed hold.
        for _ in 0..<2 {
            start.press(forDuration: 1.8)
            XCTAssertTrue(start.exists)
        }

        let center = start.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let above = center.withOffset(CGVector(dx: 0, dy: -start.frame.height))
        center.press(forDuration: 0.4, thenDragTo: above, withVelocity: .fast, thenHoldForDuration: 3.3)
        XCTAssertTrue(start.exists)
        XCTAssertFalse(starting.exists)
        capture("hold-demo-cancelled")

        // Crossing the edge after the deadline must not undo the command.
        center.press(forDuration: 3.3, thenDragTo: above, withVelocity: .fast, thenHoldForDuration: 0.2)
        XCTAssertTrue(starting.waitForExistence(timeout: 5))
        starting.tap()
        let stop = app.buttons["Остановить отопитель"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        capture("hold-demo-running")
        stop.tap()
        XCTAssertTrue(stop.exists)
        stop.press(forDuration: 6)
        let stopping = app.buttons["Показать режим ожидания"]
        XCTAssertTrue(stopping.waitForExistence(timeout: 5))
        stopping.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    func testMockStartWaitsForTelemetry() {
        verifyUnconfirmedCommand(running: false)
    }

    func testMockStopWaitsForTelemetry() {
        verifyUnconfirmedCommand(running: true)
    }

    private func verifyUnconfirmedCommand(running: Bool) {
        // FixtureHeaterAPI acknowledges the request but keeps returning the original state.
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-device", "-ui-mock-api"] + (running ? ["-ui-mock-running"] : [])
        app.launch()
        let device = app.staticTexts["Тестовый отопитель"]
        XCTAssertTrue(device.waitForExistence(timeout: 20))
        device.tap()
        let button = app.buttons[running ? "Остановить отопитель" : "Запустить отопитель"]
        let state = app.staticTexts[running ? "Работает" : "В режиме ожидания"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.press(forDuration: 3.3)
        let pendingTitle = running ? "Останавливаем…" : "Запускаем…"
        let pending = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", pendingTitle)).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        XCTAssertTrue(state.exists)
        capture(running ? "hold-waiting-for-stop" : "hold-waiting-for-start")
        let alert = app.alerts["Внимание"]
        XCTAssertTrue(alert.waitForExistence(timeout: 25))
        let noRetry = NSPredicate(format: "label CONTAINS %@", "Автоматического повтора не будет")
        XCTAssertTrue(alert.staticTexts.matching(noRetry).firstMatch.exists)
        alert.buttons["Понятно"].tap()
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(state.exists)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
