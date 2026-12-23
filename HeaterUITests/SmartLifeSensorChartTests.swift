import XCTest

#if targetEnvironment(simulator)
final class SmartLifeSensorChartTests: XCTestCase {
    func testTemperatureHistory() {
        checkChart(link: "sensorTemperature", metric: "temperature",
                   left: "7,7 °C", right: "−2,8 °C", last: "−3,1 °C", today: "4,9 °C")
    }

    func testHumidityHistory() {
        checkChart(link: "sensorHumidity", metric: "humidity",
                   left: "35,6 %", right: "64,5 %", last: "65,2 %", today: "41,8 %")
    }

    private func checkChart(link: String, metric: String, left: String, right: String,
                            last: String, today: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-test-empty", "-ui-mock-api", "-ui-smartlife", "-ui-smartlife-detail",
            "-ui-smartlife-chart-history", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"
        ]
        app.launch()
        let detail = app.descendants(matching: .any).matching(identifier: link).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 20))
        detail.tap()
        let charts = app.descendants(matching: .any).matching(identifier: "sensorChart-" + metric)
        let chart = charts.firstMatch
        let period = app.segmentedControls["sensorChartPeriod"]
        func expect(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
            let match = charts.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 6), "Ожидается «\(text)»", file: file, line: line)
        }
        func position(_ x: CGFloat, _ y: CGFloat = 0.5) -> XCUICoordinate {
            chart.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = metric + "-" + name
            shot.lifetime = .keepAlways
            self.add(shot)
        }
        func inspectWindow(_ name: String) {
            expect(last)
            XCTAssertFalse((chart.value as? String ?? "").contains("≈"))
            // These lie well inside the two plateaus and the gap, even with y-axis labels.
            let gap = position(0.56)
            let rightSide = position(0.84)
            let leftSide = position(0.29)
            gap.tap()
            expect("Нет данных")
            capture(name + "-gap")
            gap.press(forDuration: 0.12, thenDragTo: rightSide)
            expect(right)
            rightSide.press(forDuration: 0.12, thenDragTo: leftSide)
            expect(left)

            // Avoid depending on the exact pixel that an individual sample falls on.
            for x: CGFloat in [0.26, 0.28, 0.30] {
                position(x).tap()
                if (chart.value as? String ?? "").contains("≈") { break }
            }
            expect("≈")
            expect(left)
            let previous = chart.value as? String
            position(0.32).tap()
            expect(left)
            XCTAssertNotEqual(previous, chart.value as? String)
            let atCenter = chart.value as? String
            position(0.32, 0.25).tap()
            XCTAssertEqual(atCenter, chart.value as? String)
            capture(name + "-curve")
            gap.tap()
            expect("Нет данных")
        }

        inspectWindow("24h")
        period.buttons["За день"].tap()
        expect(today)
        let date = app.descendants(matching: .any).matching(identifier: "sensorChartDate").firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        // Today's only measurement is at midnight. Choosing a later time must not snap to it.
        position(0.56).tap()
        expect("Нет данных")
        app.buttons["Предыдущие сутки"].tap()
        inspectWindow("day")
        app.buttons["Следующие сутки"].tap()
        expect(today)
        position(0.56).tap()
        expect("Нет данных")
        period.buttons["Последние 24 ч"].tap()
        expect(last)
        XCTAssertFalse((chart.value as? String ?? "").contains("≈"))
    }
}
#endif
