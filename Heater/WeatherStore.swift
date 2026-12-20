import Combine
import Foundation

@MainActor protocol WeatherLocating: AnyObject {
    var isAuthorized: Bool { get }
    func currentPlace() async throws -> WeatherPlace
}

extension WeatherLocating {
    var isAuthorized: Bool { false }
}

enum WeatherLocationError: Error {
    case denied, unavailable
}

@MainActor final class WeatherStore: ObservableObject {
    // Coordinates, reading and timestamp travel together. A failed lookup
    // must never relabel the previous city's temperature with a new name.
    private struct Entry: Codable {
        var place: WeatherPlace
        var reading: WeatherReading?
        var updatedAt: Date?
    }

    private struct Saved: Codable {
        var usingLocation = false
        var city: Entry?
        var phone: Entry?
        var selected: Entry? { usingLocation ? phone : city }
    }

    private static let interval: TimeInterval = 15 * 60
    private static func storageKey(_ id: UUID) -> String { "weather.v1.\(id.uuidString)" }

    static func removeSavedPlace(for deviceID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey(deviceID))
    }
    private let key: String
    private let defaults: UserDefaults
    private let client: any WeatherProviding
    private var location: (any WeatherLocating)?
    private let clock: () -> Date
    private var request: Task<Void, Never>?

    @Published private var saved: Saved
    @Published private(set) var isLoading = false
    @Published private(set) var locationDenied = false
    @Published private(set) var errorMessage: String?

    var place: WeatherPlace? { saved.selected?.place }
    var savedCity: WeatherPlace? { saved.city?.place }
    var reading: WeatherReading? { saved.selected?.reading }
    var updatedAt: Date? { saved.selected?.updatedAt }
    var usingLocation: Bool { saved.usingLocation }
    var isStale: Bool { reading != nil && (errorMessage != nil || remaining == 0) }

    init(deviceID: UUID, client: any WeatherProviding = OpenMeteoClient(),
         location: (any WeatherLocating)? = nil, defaults: UserDefaults = .standard,
         clock: @escaping () -> Date = Date.init) {
        let key = Self.storageKey(deviceID)
        self.key = key
        self.defaults = defaults
        self.client = client
        self.location = location
        self.clock = clock
        saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        if saved.usingLocation && !locator.isAuthorized { denyLocation() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: key) }
    }

    private var locator: any WeatherLocating {
        if let location { return location }
        let service = PhoneWeatherLocation()
        location = service
        return service
    }

    private func denyLocation() {
        locationDenied = true
        saved.phone = nil
        save()
        errorMessage = "Нет доступа к геопозиции. Выберите город вручную."
    }

    private var remaining: TimeInterval {
        guard let updatedAt, reading != nil else { return 0 }
        let age = clock().timeIntervalSince(updatedAt)
        return age >= 0 ? max(0, Self.interval - age) : 0
    }

    func searchCities(_ query: String) async throws -> [WeatherPlace] {
        try await client.search(query)
    }

    func selectCity(_ city: WeatherPlace) async { await load(city: city) }
    func useLocation() async { await load(city: nil) }

    func retry() async {
        guard usingLocation || savedCity != nil else { return }
        await load(city: usingLocation ? nil : savedCity)
    }

    func refreshIfNeeded() async {
        // The permission sheet also changes scenePhase. Join the button's
        // request and never trigger a new permission prompt on activation.
        guard !Task.isCancelled else { return }
        if usingLocation {
            if let request, !request.isCancelled {
                await request.value
                return
            }
            if !locator.isAuthorized {
                if !locationDenied { denyLocation() }
                return
            }
        }
        if remaining == 0 { await retry() }
    }

    // Owned by the dashboard's foreground task. On return, sleep only for
    // the unused part of the cache lifetime. A failed fetch must not spin.
    func runWhileVisible() async {
        while !Task.isCancelled {
            await refreshIfNeeded()
            let delay = remaining
            do { try await Task.sleep(for: .seconds(delay > 0 ? delay : Self.interval)) }
            catch { return }
        }
    }

    // nil denotes an explicit choice of phone location, never a default
    // for an unconfigured heater. Selecting a city never creates a locator.
    private func load(city: WeatherPlace?) async {
        guard !Task.isCancelled else { return }
        if let request, !request.isCancelled, usingLocation == (city == nil),
           city == nil || city?.id == savedCity?.id {
            await request.value
            return
        }
        request?.cancel()
        saved.usingLocation = city == nil
        if let city {
            saved.phone = nil
            if city.id != savedCity?.id { saved.city = Entry(place: city) }
            else { saved.city?.place = city }
        }
        save()
        isLoading = true
        locationDenied = false
        errorMessage = nil
        let task = Task { await self.fetch(city: city) }
        request = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if request == task {
            request = nil
            isLoading = false
        }
    }

    private func fetch(city: WeatherPlace?) async {
        do {
            try Task.checkCancellation()
            let target: WeatherPlace
            if let city {
                target = city
            } else {
                target = try await locator.currentPlace()
                try Task.checkCancellation()
                if saved.phone?.place.id != target.id {
                    saved.phone = Entry(place: target)
                    save()
                }
            }
            let value = try await client.current(at: target)
            // Also protects against a provider returning success after cancellation.
            try Task.checkCancellation()
            let entry = Entry(place: target, reading: value, updatedAt: clock())
            if city == nil { saved.phone = entry } else { saved.city = entry }
            save()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            switch error {
            case WeatherLocationError.denied:
                denyLocation()
            case WeatherLocationError.unavailable where reading == nil:
                errorMessage = "Не удалось определить местоположение. Выберите город вручную."
            default:
                errorMessage = reading == nil ? "Погода недоступна" : "Данные не обновились"
            }
        }
    }
}
