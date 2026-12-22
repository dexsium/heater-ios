import XCTest
import UserNotifications
@testable import Heater

final class PushDeliveryTests: XCTestCase {
    @MainActor func testSystemAndInboxChoicesAreIndependentAndScopedToCard() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        let delivery = PushDelivery()
        XCTAssertTrue(NoticeKind.error.enabled(first, defaults: defaults))
        XCTAssertTrue(delivery.kinds(first, defaults: defaults).isEmpty)
        defaults.set(true, forKey: NoticeKind.error.key(for: first))
        defaults.set(false, forKey: NoticeKind.error.inboxKey(first))
        XCTAssertFalse(NoticeKind.error.enabled(first, defaults: defaults))
        XCTAssertEqual(delivery.kinds(first, defaults: defaults), ["error"])
        XCTAssertTrue(delivery.kinds(second, defaults: defaults).isEmpty)
    }

    func testDeniedPermissionPausesSubscriptionAndReauthorizationRestoresIt() {
        let blocked = PushPermission(authorization: .denied, alerts: .disabled, lockScreen: .disabled,
                                     sound: .disabled, summary: .disabled)
        let quiet = PushPermission(authorization: .provisional, alerts: .disabled, lockScreen: .disabled,
                                   sound: .disabled, summary: .enabled)
        XCTAssertFalse(blocked.canNotify)
        XCTAssertTrue(quiet.canNotify)
        XCTAssertNotEqual(blocked.label, quiet.label)
        XCTAssertEqual(PushSubscription.action(selected: true, wasActive: true, compatible: true, allowed: blocked.canNotify), .unsubscribe)
        XCTAssertEqual(PushSubscription.action(selected: true, wasActive: false, compatible: true, allowed: blocked.canNotify), .paused)
        XCTAssertEqual(PushSubscription.action(selected: true, wasActive: false, compatible: true, allowed: true), .subscribe)
    }

    func testSignatureGuardAndUnsubscriptionWithoutAPNs() {
        XCTAssertEqual(PushSubscription.action(selected: true, wasActive: true, compatible: false, allowed: true), .incompatible)
        XCTAssertEqual(PushSubscription.action(selected: false, wasActive: true, compatible: false, allowed: true), .incompatible)
        XCTAssertEqual(PushSubscription.action(selected: false, wasActive: true, compatible: true, allowed: false), .unsubscribe)
        XCTAssertEqual(PushSubscription.action(selected: false, wasActive: false, compatible: true, allowed: true), .disabled)
    }

    @MainActor func testTransientFailureRetriesOnceWithSameRequest() async throws {
        var calls = 0
        let reply = try await PushDelivery.sendSubscription(retryDelay: .zero) {
            calls += 1
            if calls == 1 { throw URLError(.timedOut) }
            return CloudPowerResponse(result: "registered")
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(reply.result, "registered")
    }

    @MainActor func testRetryIsBoundedAndSkipsAuthenticationErrors() async {
        for code in [URLError.Code.networkConnectionLost, .userAuthenticationRequired, .cancelled] {
            var calls = 0
            do {
                _ = try await PushDelivery.sendSubscription(retryDelay: .zero) {
                    calls += 1
                    throw URLError(code)
                }
                XCTFail("Expected subscription failure")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, code)
            }
            XCTAssertEqual(calls, code == .networkConnectionLost ? 2 : 1)
        }
    }

    func testOnlyExplicitTestResponseSchedulesNotification() {
        XCTAssertEqual(PushCheck(result: "scheduled"), .scheduled)
        XCTAssertEqual(PushCheck(result: "busy"), .busy)
        XCTAssertEqual(PushCheck(result: "unavailable"), .unavailable)
        XCTAssertEqual(PushCheck(result: "unregistered"), .unregistered)
        XCTAssertEqual(PushCheck(result: "registered"), .failed)
        XCTAssertEqual(PushCheck(result: "checking"), .failed)
    }

    func testVoltageEventsDoNotMatchScheduleSeparator() {
        for text in ["Низкое напряжение питания · 10.7 В", "Высокое напряжение питания · 32.2 В",
                     "Питание ниже 11,5 В", "Питание выше 17 В"] {
            XCTAssertEqual(NoticeKind.classify(text), .lowVoltage)
        }
        XCTAssertEqual(NoticeKind.classify("Запуск · Таймер"), .schedule)
    }
}
