import XCTest

final class SettingsTileTests: XCTestCase {
    func testConnectionTilesAndAllSettingsLinks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-test-device", "-ui-mock-api", "-ui-settings-preview",
            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"
        ]
        app.launch()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitForExistence(timeout: 25))

        let tiles = [
            ("settingsModuleTile", "Связь с ESP32", "Есть связь"),
            ("settingsHeaterTile", "Отопитель", "Отвечает")
        ]
        for (id, label, value) in tiles {
            let tile = app.descendants(matching: .any).matching(identifier: id)
                .matching(NSPredicate(format: "value == %@", value)).firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 12), "\(id) должен сообщать «\(value)»")
            XCTAssertEqual(tile.label, label)
            XCTAssertTrue(app.frame.intersects(tile.frame), "\(label) не виден на экране настроек")
        }

        let links = [
            "Устройство", "Подключение", "Климат-контроль", "Радиосвязь", "Диагностика",
            "Топливо", "История и графики", "Таймер и расписание", "Уведомления", "Обслуживание"
        ]
        for label in links {
            XCTContext.runActivity(named: label) { _ in
                let climate = label == "Климат-контроль"
                let button = app.buttons[climate ? "climateControlLink" : label]
                let link = button.exists ? button : app.staticTexts[label]
                for _ in 0..<3 {
                    if link.exists && link.isHittable { break }
                    app.swipeUp()
                }
                XCTAssertTrue(link.exists && link.isHittable, "Недоступен пункт «\(label)»")
                link.tap()
                if climate {
                    let close = app.buttons["Закрыть климат-контроль"]
                    XCTAssertTrue(close.waitForExistence(timeout: 12))
                    close.tap()
                    XCTAssertTrue(close.waitForNonExistence(timeout: 12))
                } else {
                    let title = label == "История и графики" ? "История" : label
                    let destination = app.navigationBars[title]
                    XCTAssertTrue(destination.waitForExistence(timeout: 12))
                    // Only use the leading navigation button, never a trailing toolbar action.
                    let middle = destination.frame.midX
                    guard let back = destination.buttons.allElementsBoundByIndex.first(where: {
                        $0.frame.midX < middle && $0.isHittable
                    }) else {
                        XCTFail("Не найдена кнопка возврата из раздела «\(title)»")
                        return
                    }
                    back.tap()
                }
                XCTAssertTrue(settings.waitForExistence(timeout: 12))
            }
        }
    }
}
