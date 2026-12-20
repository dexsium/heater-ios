import Foundation

struct WeatherPlace: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double
    let region: String?
    let country: String?

    // Keep the selection stable if the provider localizes a name differently.
    var id: String { "\(latitude),\(longitude)" }

    init(name: String, latitude: Double, longitude: Double, region: String? = nil, country: String? = nil) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.latitude = latitude == 0 ? 0 : latitude
        self.longitude = longitude == 0 ? 0 : longitude
        self.region = Self.label(region)
        self.country = Self.label(country)
    }

    private static func label(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    fileprivate var validCoordinates: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

struct WeatherReading: Codable, Equatable, Sendable {
    let temperature: Double
    let code: Int
    let isDay: Bool

    var temperatureText: String {
        guard temperature.isFinite, (-100...100).contains(temperature) else { return "—" }
        let degrees = Int(temperature.rounded())
        return degrees < 0 ? "−\(abs(degrees)) °C" : "\(degrees) °C"
    }

    var symbol: String { condition.symbol }
    var conditionText: String { condition.text }

    // WMO interpretation codes from https://open-meteo.com/en/docs
    private var condition: (symbol: String, text: String) {
        switch code {
        case 0: return (isDay ? "sun.max.fill" : "moon.stars.fill", "Ясно")
        case 1: return (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Малооблачно")
        case 2: return (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Переменная облачность")
        case 3: return ("cloud.fill", "Пасмурно")
        case 45: return ("cloud.fog.fill", "Туман")
        case 48: return ("cloud.fog.fill", "Туман с инеем")
        case 51, 53, 55: return ("cloud.drizzle.fill", "Морось")
        case 56, 57: return ("cloud.sleet.fill", "Ледяная морось")
        case 61, 63: return ("cloud.rain.fill", "Дождь")
        case 65: return ("cloud.heavyrain.fill", "Сильный дождь")
        case 66, 67: return ("cloud.sleet.fill", "Ледяной дождь")
        case 71, 73: return ("cloud.snow.fill", "Снег")
        case 75: return ("cloud.snow.fill", "Сильный снег")
        case 77: return ("snowflake", "Снежные зёрна")
        case 80, 81: return (isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill", "Ливень")
        case 82: return ("cloud.heavyrain.fill", "Сильный ливень")
        case 85, 86: return ("cloud.snow.fill", "Снежные заряды")
        case 95: return ("cloud.bolt.rain.fill", "Гроза")
        case 96, 99: return ("cloud.hail.fill", "Гроза с градом")
        case 97: return ("cloud.bolt.rain.fill", "Сильная гроза")
        default: return ("questionmark.circle", "Погодные условия неизвестны")
        }
    }
}

protocol WeatherProviding: Sendable {
    func search(_ query: String) async throws -> [WeatherPlace]
    func current(at place: WeatherPlace) async throws -> WeatherReading
}

struct OpenMeteoClient: WeatherProviding {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport

    // Isolate public weather requests from heater sessions and saved credentials.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: WeatherNoRedirect(), delegateQueue: nil)
    }()

    init() {
        self.init(transport: { try await Self.session.data(for: $0) })
    }

    init(transport: @escaping Transport) {
        self.transport = transport
    }

    func search(_ query: String) async throws -> [WeatherPlace] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return [] }
        let response: Search = try await fetch(host: "geocoding-api.open-meteo.com", path: "/v1/search", query: [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "language", value: "ru"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "count", value: "10")
        ])
        guard response.error != true else { throw URLError(.cannotParseResponse) }
        var seen = Set<WeatherPlace.ID>()
        return (response.results ?? []).compactMap { match in
            guard let place = match.place, seen.insert(place.id).inserted else { return nil }
            return place
        }
    }

    func current(at place: WeatherPlace) async throws -> WeatherReading {
        guard place.validCoordinates else { throw URLError(.badURL) }
        let weather: Forecast = try await fetch(host: "api.open-meteo.com", path: "/v1/forecast", query: [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "temperature_unit", value: "celsius")
        ])
        let current = weather.current
        guard weather.error != true, (weather.current_units?.temperature_2m ?? "°C") == "°C",
              (-100...100).contains(current.temperature_2m), (0...1).contains(current.is_day)
        else { throw URLError(.cannotParseResponse) }
        return WeatherReading(temperature: current.temperature_2m, code: current.weather_code, isDay: current.is_day == 1)
    }

    private func fetch<T: Decodable>(host: String, path: String, query: [URLQueryItem]) async throws -> T {
        try Task.checkCancellation()
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        parts.queryItems = query
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              !data.isEmpty, data.count <= 131_072 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct Search: Decodable {
        let error: Bool?
        let results: [Match]?

        struct Match: Decodable {
            let place: WeatherPlace?
            private enum CodingKeys: CodingKey { case name, latitude, longitude, admin1, country }

            // Skip a damaged entry without dropping other towns in the response.
            init(from decoder: Decoder) throws {
                guard let data = try? decoder.container(keyedBy: CodingKeys.self),
                      let name = try? data.decode(String.self, forKey: .name),
                      let latitude = try? data.decode(Double.self, forKey: .latitude),
                      let longitude = try? data.decode(Double.self, forKey: .longitude) else {
                    place = nil
                    return
                }
                let value = WeatherPlace(name: name, latitude: latitude, longitude: longitude,
                                         region: try? data.decode(String.self, forKey: .admin1),
                                         country: try? data.decode(String.self, forKey: .country))
                place = !value.name.isEmpty && value.validCoordinates ? value : nil
            }
        }
    }

    private struct Forecast: Decodable {
        let error: Bool?
        let current: Current
        let current_units: Units?
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code, is_day: Int
        }
        struct Units: Decodable { let temperature_2m: String? }
    }
}

private final class WeatherNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
