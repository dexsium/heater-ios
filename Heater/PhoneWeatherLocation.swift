import CoreLocation
import MapKit

/// Created lazily by WeatherStore. Opening the dashboard or city search needs no authorization.
@MainActor
final class PhoneWeatherLocation: NSObject, WeatherLocating, @preconcurrency CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var request: CheckedContinuation<CLLocation, Error>?
    private var timeout: Task<Void, Never>?
    private var requestID: UUID?
    private var locating = false
    var isAuthorized: Bool {
        let status = (manager ?? CLLocationManager()).authorizationStatus
        return status == .authorizedAlways || status == .authorizedWhenInUse
    }

    func currentPlace() async throws -> WeatherPlace {
        try Task.checkCancellation()
        let token = UUID()
        let fix: CLLocation = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                finish(.failure(CancellationError()))
                let manager = CLLocationManager()
                self.manager = manager
                request = continuation
                requestID = token
                manager.desiredAccuracy = kCLLocationAccuracyReduced
                manager.delegate = self
                if manager.authorizationStatus == .notDetermined {
                    manager.requestWhenInUseAuthorization()
                } else {
                    locationManagerDidChangeAuthorization(manager)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.requestID == token else { return }
                self?.finish(.failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
        // A weather forecast does not require the precise position of the phone.
        let lat = (fix.coordinate.latitude * 100).rounded() / 100
        let lon = (fix.coordinate.longitude * 100).rounded() / 100
        let area = CLLocation(latitude: lat, longitude: lon)
        var name = "Текущее местоположение"
        if let reverse = MKReverseGeocodingRequest(location: area) {
            reverse.preferredLocale = Locale(identifier: "ru_RU")
            let deadline = Task {
                try await Task.sleep(for: .seconds(4))
                reverse.cancel()
            }
            defer { deadline.cancel() }
            if let items = try? await reverse.mapItems,
               let city = items.first?.addressRepresentations?.cityName,
               !city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = city
            }
        }
        try Task.checkCancellation()
        return WeatherPlace(name: name, latitude: lat, longitude: lon)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        switch manager.authorizationStatus {
        case .notDetermined: return
        case .authorizedAlways, .authorizedWhenInUse:
            guard !locating else { return }
            locating = true
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.finish(.failure(WeatherLocationError.unavailable))
            }
            manager.requestLocation()
        case .denied, .restricted:
            finish(.failure(WeatherLocationError.denied))
        @unknown default:
            finish(.failure(WeatherLocationError.unavailable))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager else { return }
        guard let location = locations.last(where: {
            CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy >= 0 &&
            abs($0.timestamp.timeIntervalSinceNow) < 900
        }) else {
            finish(.failure(WeatherLocationError.unavailable))
            return
        }
        finish(.success(location))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        let denied = (error as? CLError)?.code == .denied
        finish(.failure(denied ? WeatherLocationError.denied : WeatherLocationError.unavailable))
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        let pending = request
        request = nil
        requestID = nil
        locating = false
        timeout?.cancel()
        timeout = nil
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        pending?.resume(with: result)
    }
}
