import Foundation
import XCTest
@testable import Heater

@MainActor private final class WeatherStub: WeatherProviding {
    var calls: [WeatherPlace] = []
    var results: [WeatherPlace] = []
    var result: Result<WeatherReading, Error> = .success(WeatherReading(temperature: -8, code: 71, isDay: true))
    var pauseNext: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?

    func search(_ query: String) async throws -> [WeatherPlace] {
        results.filter { $0.name.contains(query) }
    }

    func current(at place: WeatherPlace) async throws -> WeatherReading {
        calls.append(place)
        let captured = result
        if let pauseNext {
            self.pauseNext = nil
            // Deliberately ignore cancellation to exercise late completion.
            await withCheckedContinuation {
                continuation = $0
                pauseNext.fulfill()
            }
        }
        return try captured.get()
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor private final class LocationStub: WeatherLocating {
    var calls = 0
    var result: Result<WeatherPlace, WeatherLocationError> = .failure(.denied)
    var isAuthorized: Bool {
        if case .success = result { return true }
        return false
    }
    func currentPlace() async throws -> WeatherPlace {
        calls += 1
        return try result.get()
    }
}

@MainActor private final class WeatherFixture {
    let suite = "weather.tests.\(UUID().uuidString)"
    lazy var defaults = UserDefaults(suiteName: suite)!
    let device = UUID()
    let client = WeatherStub()
    let locator = LocationStub()
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func open(_ id: UUID? = nil) -> WeatherStore {
        WeatherStore(deviceID: id ?? device, client: client, location: locator,
                     defaults: defaults, clock: { self.now })
    }

    func clear() { defaults.removePersistentDomain(forName: suite) }
}

final class WeatherStoreTests: XCTestCase {
    private let village = WeatherPlace(name: "Озёрное", latitude: 54.2, longitude: 73.7, region: "Омская область")
    private let namesake = WeatherPlace(name: "Озёрное", latitude: 56.4, longitude: 81.5)
    private let sunny = WeatherReading(temperature: 12, code: 0, isDay: true)

    @MainActor func testManualSelectionIsLocalToOneHeaterAndPersistsWithoutLocationAccess() async {
        let f = WeatherFixture()
        defer { f.clear() }
        let first = f.open()
        await first.refreshIfNeeded()
        f.client.results = [village, namesake]
        let matches = try? await first.searchCities("Озёр")
        XCTAssertEqual(matches, [village, namesake])
        XCTAssertNil(first.place)
        XCTAssertTrue(f.client.calls.isEmpty)
        await first.selectCity(village)
        let secondID = UUID()
        let second = f.open(secondID)
        XCTAssertNil(second.place)
        XCTAssertNil(second.reading)
        f.client.result = .success(sunny)
        await second.selectCity(namesake)
        f.locator.result = .success(namesake)
        let restored = f.open()
        XCTAssertEqual(restored.savedCity, village)
        XCTAssertEqual(restored.place, village)
        XCTAssertEqual(restored.reading?.temperature, -8)
        XCTAssertEqual(restored.updatedAt, f.now)
        XCTAssertFalse(restored.usingLocation)
        XCTAssertEqual(f.open(secondID).reading, sunny)
        f.now.addTimeInterval(899)
        await restored.refreshIfNeeded()
        XCTAssertEqual(f.client.calls, [village, namesake])
        f.now.addTimeInterval(1)
        await restored.refreshIfNeeded()
        XCTAssertEqual(f.client.calls, [village, namesake, village])
        XCTAssertEqual(f.locator.calls, 0)
    }

    @MainActor func testOfflineCacheStaysWithItsCoordinatesAndRetryCanRecover() async {
        let f = WeatherFixture()
        defer { f.clear() }
        await f.open().selectCity(village)
        let stamp = f.now
        f.now.addTimeInterval(901)
        f.client.result = .failure(URLError(.notConnectedToInternet))
        let store = f.open()
        await store.refreshIfNeeded()
        XCTAssertEqual(store.reading?.temperature, -8)
        XCTAssertEqual(store.updatedAt, stamp)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.errorMessage, "Данные не обновились")
        await store.selectCity(namesake)
        XCTAssertNil(store.reading)
        XCTAssertNil(store.updatedAt)
        XCTAssertEqual(store.errorMessage, "Погода недоступна")
        let restored = f.open()
        XCTAssertEqual(restored.place, namesake)
        XCTAssertNil(restored.reading)
        f.client.result = .success(sunny)
        await restored.retry()
        XCTAssertEqual(restored.reading, sunny)
        XCTAssertEqual(restored.updatedAt, f.now)
        XCTAssertNil(restored.errorMessage)
        XCTAssertFalse(restored.isStale)
    }

    @MainActor func testLocationRefusalKeepsSavedCityAndManualRetryNeedsNoPermission() async throws {
        let f = WeatherFixture()
        defer { f.clear() }
        let store = f.open()
        await store.selectCity(village)
        await store.useLocation()
        await store.refreshIfNeeded()
        await store.refreshIfNeeded()
        XCTAssertTrue(store.locationDenied)
        XCTAssertNil(store.reading)
        XCTAssertEqual(f.client.calls, [village])
        let restored = f.open()
        XCTAssertTrue(restored.usingLocation)
        let chosen = try XCTUnwrap(restored.savedCity)
        XCTAssertEqual(chosen, village)
        f.client.result = .failure(URLError(.notConnectedToInternet))
        await restored.selectCity(chosen)
        XCTAssertFalse(restored.usingLocation)
        XCTAssertFalse(restored.locationDenied)
        XCTAssertEqual(restored.reading?.temperature, -8)
        XCTAssertTrue(restored.isStale)
        XCTAssertEqual(f.locator.calls, 1)
    }

    @MainActor func testLocationRetryAfterPermissionAndMovingToANewPlace() async {
        let f = WeatherFixture()
        defer { f.clear() }
        let store = f.open()
        await store.useLocation()
        f.locator.result = .success(village)
        await store.retry()
        XCTAssertFalse(store.locationDenied)
        XCTAssertEqual(store.place, village)
        let reopened = f.open()
        await reopened.refreshIfNeeded()
        XCTAssertEqual(f.locator.calls, 2)
        XCTAssertEqual(reopened.reading?.temperature, -8)
        f.locator.result = .success(namesake)
        f.client.result = .failure(URLError(.notConnectedToInternet))
        f.now.addTimeInterval(920)
        await reopened.refreshIfNeeded()
        XCTAssertEqual(reopened.place, namesake)
        XCTAssertNil(reopened.reading)
        XCTAssertNil(f.open().reading)
        XCTAssertEqual(f.client.calls, [village, namesake])
    }

    @MainActor func testRevokedPermissionOnLaunchDoesNotPromptAndRecoversAfterSettings() async {
        let f = WeatherFixture()
        defer { f.clear() }
        f.locator.result = .success(village)
        await f.open().useLocation()
        f.locator.result = .failure(.denied)
        let reopened = f.open()
        XCTAssertTrue(reopened.locationDenied)
        XCTAssertNil(reopened.place)
        XCTAssertNil(reopened.reading)
        await reopened.refreshIfNeeded()
        f.now.addTimeInterval(1200)
        await reopened.refreshIfNeeded()
        XCTAssertEqual(f.locator.calls, 1)
        XCTAssertEqual(f.client.calls, [village])
        f.locator.result = .success(namesake)
        await reopened.refreshIfNeeded()
        XCTAssertFalse(reopened.locationDenied)
        XCTAssertEqual(reopened.place, namesake)
        XCTAssertEqual(f.locator.calls, 2)
        XCTAssertEqual(f.client.calls, [village, namesake])
    }

    @MainActor func testLateReplyCannotReplaceNewCityOrItsSavedReading() async {
        let f = WeatherFixture()
        defer { f.clear() }
        let store = f.open()
        let started = expectation(description: "First city requested")
        f.client.pauseNext = started
        let old = Task { await store.selectCity(village) }
        await fulfillment(of: [started], timeout: 2)
        f.client.result = .success(sunny)
        await store.selectCity(namesake)
        f.client.resume()
        await old.value
        XCTAssertEqual(store.place, namesake)
        XCTAssertEqual(store.reading, sunny)
        XCTAssertEqual(f.open().reading, sunny)
        XCTAssertFalse(store.isLoading)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor func testConcurrentRefreshJoinsTheExistingRequest() async {
        let f = WeatherFixture()
        defer { f.clear() }
        let store = f.open()
        let started = expectation(description: "City requested")
        f.client.pauseNext = started
        let first = Task { await store.selectCity(village) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.isLoading)
        Task { f.client.resume() }
        await store.refreshIfNeeded()
        await first.value
        XCTAssertEqual(f.client.calls, [village])
        XCTAssertFalse(store.isLoading)
    }

    @MainActor func testLeavingDashboardCancelsRefreshAndReturnRetriesOnlyIfDue() async {
        let f = WeatherFixture()
        defer { f.clear() }
        let store = f.open()
        await store.selectCity(village)
        f.now.addTimeInterval(910)
        f.client.result = .success(sunny)
        let started = expectation(description: "Foreground refresh")
        f.client.pauseNext = started
        let visible = Task { await store.runWhileVisible() }
        await fulfillment(of: [started], timeout: 2)
        visible.cancel()
        f.client.resume()
        await visible.value
        XCTAssertEqual(store.reading?.temperature, -8)
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isLoading)
        await store.refreshIfNeeded()
        await store.refreshIfNeeded()
        XCTAssertEqual(f.client.calls.count, 3)
        XCTAssertEqual(store.reading, sunny)
    }
}
