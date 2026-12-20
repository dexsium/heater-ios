import SwiftUI

extension WeatherStore {
    static func forDashboard(_ id: UUID) -> WeatherStore {
        #if DEBUG && targetEnvironment(simulator)
        if WeatherSample.preview || WeatherSample.testing {
            return WeatherStore(deviceID: id, client: WeatherSample(),
                                defaults: UserDefaults(suiteName: "weather-simulator-samples")!)
        }
        #endif
        return WeatherStore(deviceID: id)
    }
}

#if DEBUG && targetEnvironment(simulator)
struct WeatherSample: WeatherProviding {
    static let city = WeatherPlace(name: "Омск", latitude: 54.99, longitude: 73.37,
                                   region: "Омская область", country: "Россия")
    private static let args = ProcessInfo.processInfo.arguments
    static let preview = args.contains("-ui-weather-preview") && args.contains("-ui-mock-api")
        && args.contains("-ui-test-device")
    static let testing = args.contains("-ui-weather-test") && args.contains("-ui-mock-api")

    func search(_ query: String) async throws -> [WeatherPlace] {
        Self.city.name.localizedCaseInsensitiveContains(query) ? [Self.city] : []
    }
    func current(at place: WeatherPlace) async throws -> WeatherReading {
        if Self.args.contains("-ui-weather-offline") { throw URLError(.notConnectedToInternet) }
        return WeatherReading(temperature: -17, code: 73, isDay: false)
    }
}

#Preview("Погода · Омск") {
    @Previewable @StateObject var model = WeatherStore(deviceID: UUID(), client: WeatherSample(),
        defaults: UserDefaults(suiteName: "weather-swiftui-preview")!)
    WeatherSettings(weather: model)
        .preferredColorScheme(.dark)
        .task { await model.selectCity(WeatherSample.city) }
}
#endif
