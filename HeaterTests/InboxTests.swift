import XCTest
@testable import Heater

final class InboxTests: XCTestCase {
    @MainActor func testRestoreReadAndSeparateDevices() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let first = SavedDevice(name: "Баня", host: "192.0.2.1")
        let second = SavedDevice(name: "Дача", host: "192.0.2.2")
        let inbox = NotificationInbox(defaults: prefs)
        let events = [HeaterActivity.Event(id: 1, at: 100, text: "Запуск подтверждён"),
                      HeaterActivity.Event(id: 2, at: 115, text: "Идёт остановка и охлаждение"),
                      HeaterActivity.Event(id: 3, at: 150, text: "Продувка завершена. Отопитель выключен")]
        inbox.record(.started, device: first, text: "Запуск", date: Date(timeIntervalSince1970: 101))
        inbox.merge(events, device: first)
        XCTAssertEqual(inbox.unread, 3)
        XCTAssertEqual(inbox.items.first?.kind, .stopped)
        inbox.mark()
        let reopened = NotificationInbox(defaults: prefs)
        reopened.merge(events, device: first)
        XCTAssertEqual(reopened.unread, 0)
        prefs.set(false, forKey: NoticeKind.stopping.inboxKey(second.id))
        reopened.merge(events, device: second)
        XCTAssertEqual(reopened.unread, 2)
        XCTAssertEqual(reopened.items.count, 5)
        reopened.remove(first.id)
        XCTAssertEqual(reopened.items.count, 2)
        XCTAssertTrue(reopened.items.allSatisfy { $0.device == second.id })
    }
}
