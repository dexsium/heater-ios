import Foundation
import XCTest
@testable import Heater

private func weatherReply(_ request: URLRequest, _ json: String, status: Int = 200,
                          url: URL? = nil) throws -> (Data, URLResponse) {
    let requestedURL = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(HTTPURLResponse(url: url ?? requestedURL, statusCode: status,
                                                 httpVersion: nil, headerFields: nil))
    return (Data(json.utf8), response)
}

private func weatherQuery(_ request: URLRequest, host: String, path: String) throws -> [String: String] {
    let url = try XCTUnwrap(request.url)
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertNil(request.httpBody)
    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    XCTAssertEqual(url.scheme, "https")
    XCTAssertEqual(url.host, host)
    XCTAssertEqual(url.path, path)
    XCTAssertNil(url.user)
    XCTAssertNil(url.password)
    XCTAssertNil(url.fragment)
    let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    var result = [String: String]()
    for item in items {
        XCTAssertNil(result[item.name])
        result[item.name] = item.value
    }
    return result
}

final class WeatherClientTests: XCTestCase {
    private let town = WeatherPlace(name: "Город", latitude: 54.91, longitude: 73.21)

    func testRussianSearchEscapesInputSkipsBadRowsAndKeepsNamesakes() async throws {
        let client = OpenMeteoClient { request in
            let query = try weatherQuery(request, host: "geocoding-api.open-meteo.com", path: "/v1/search")
            XCTAssertEqual(query, ["language": "ru", "count": "10", "format": "json", "name": "Мир + А&Б#"])
            XCTAssertTrue(request.url?.absoluteString.contains("%2B") == true)
            return try weatherReply(request, """
            {"results":[
                {"name":" Мир ","latitude":54.91,"longitude":73.21,"admin1":" Область ","country":"Россия"},
                {"name":"Дубль","latitude":54.91,"longitude":73.21},
                {"name":"Без широты","longitude":73},
                {"name":"Ошибочное поле","latitude":"?","longitude":12},
                {"name":"Неверная широта","latitude":-91,"longitude":12},
                {"name":"Неверная долгота","latitude":30,"longitude":181},
                {"name":"  ","latitude":12,"longitude":32},null,
                {"name":"Мир","latitude":55,"longitude":-70,"admin1":"","country":null}
            ]}
            """)
        }
        let places = try await client.search("  Мир + А&Б#\n")
        XCTAssertEqual(places, [
            WeatherPlace(name: "Мир", latitude: 54.91, longitude: 73.21, region: "Область", country: "Россия"),
            WeatherPlace(name: "Мир", latitude: 55, longitude: -70)
        ])
        XCTAssertEqual(places.first?.id, town.id)
        XCTAssertEqual(Set(places.map(\.id)).count, 2)
        let saved = try JSONEncoder().encode(places)
        XCTAssertEqual(try JSONDecoder().decode([WeatherPlace].self, from: saved), places)
    }

    func testEmptySearchAndInvalidLocationsMakeNoRequest() async throws {
        let offline = OpenMeteoClient { _ in
            XCTFail("Unexpected transport call")
            throw URLError(.notConnectedToInternet)
        }
        for input in [" ", " А ", "\n"] {
            let places = try await offline.search(input)
            XCTAssertTrue(places.isEmpty)
        }
        let invalid: [(Double, Double)] = [(91, 0), (0, -181), (.nan, 0), (0, .infinity)]
        for point in invalid {
            do {
                _ = try await offline.current(at: WeatherPlace(name: "x", latitude: point.0, longitude: point.1))
                XCTFail("Accepted invalid coordinates")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badURL)
            }
        }
        let noResults = OpenMeteoClient { try weatherReply($0, #"{"generationtime_ms":0.2}"#) }
        let results = try await noResults.search("Посёлок")
        XCTAssertTrue(results.isEmpty)
    }

    func testCurrentOnlySendsCoordinatesAndRequestedFields() async throws {
        let client: WeatherProviding = OpenMeteoClient { request in
            let query = try weatherQuery(request, host: "api.open-meteo.com", path: "/v1/forecast")
            XCTAssertEqual(query, ["latitude": "54.91", "longitude": "73.21",
                                   "current": "temperature_2m,weather_code,is_day", "temperature_unit": "celsius"])
            return try weatherReply(request, """
            {"current_units":{"temperature_2m":"°C"},
             "current":{"temperature_2m":-16.8,"weather_code":0,"is_day":0,"interval":900}}
            """)
        }
        let value = try await client.current(at: town)
        XCTAssertEqual(value, WeatherReading(temperature: -16.8, code: 0, isDay: false))
        XCTAssertEqual(value.temperatureText, "−17 °C")
        XCTAssertEqual(value.symbol, "moon.stars.fill")
        XCTAssertEqual(value.conditionText, "Ясно")
        let saved = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(WeatherReading.self, from: saved), value)
    }

    func testWeatherFormattingAndSymbolCoverage() {
        let cases: [(Double, String)] = [(-0.5, "−1 °C"), (-0.2, "0 °C"), (0, "0 °C"), (3.5, "4 °C"), (.nan, "—")]
        for (raw, text) in cases {
            XCTAssertEqual(WeatherReading(temperature: raw, code: 0, isDay: true).temperatureText, text)
        }
        let codes = [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67,
                     71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 97, 99]
        let unknown = WeatherReading(temperature: 8, code: 123, isDay: true)
        XCTAssertEqual(unknown.symbol, "questionmark.circle")
        for code in codes {
            let day = WeatherReading(temperature: 8, code: code, isDay: true)
            let night = WeatherReading(temperature: 8, code: code, isDay: false)
            XCTAssertFalse(day.conditionText.isEmpty)
            XCTAssertNotEqual(day.conditionText, unknown.conditionText)
            XCTAssertNotEqual(day.symbol, unknown.symbol)
            XCTAssertNotEqual(night.symbol, unknown.symbol)
            if [0, 1, 2, 80, 81].contains(code) {
                XCTAssertTrue(day.symbol.contains("sun"))
                XCTAssertTrue(night.symbol.contains("moon"))
            }
        }
    }

    func testRejectsIncompleteWeatherWrongUnitsAndUntrustedResponses() async {
        let body = #"{"current":{"temperature_2m":-17,"weather_code":71,"is_day":1}}"#
        for json in [
            "{}", #"{"error":true}"#, body.replacingOccurrences(of: "-17", with: "null"),
            body.replacingOccurrences(of: "-17", with: "500"),
            body.replacingOccurrences(of: "71", with: "false"),
            body.replacingOccurrences(of: #""is_day":1"#, with: #""is_day":2"#),
            body.replacingOccurrences(of: #""current":"#, with: #""current_units":{"temperature_2m":"°F"},"current":"#),
            body + String(repeating: " ", count: 131_072)
        ] {
            let client = OpenMeteoClient { try weatherReply($0, json) }
            do {
                _ = try await client.current(at: town)
                XCTFail("Invalid weather was accepted")
            } catch {}
        }
        for status in [200, 302, 429, 503] {
            let client = OpenMeteoClient { request in
                let redirect = status == 200 ? URL(string: "http://api.open-meteo.com/v1/forecast") : nil
                return try weatherReply(request, body, status: status, url: redirect)
            }
            do {
                _ = try await client.current(at: town)
                XCTFail("Untrusted response")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse)
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
    }
}
