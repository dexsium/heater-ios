#if DEBUG
import Foundation

// Used only with the explicit UI-test launch argument; never talks to a network.
actor FixtureHeaterAPI: HeaterAPI {
    private var configured = false
    private let failSearch = ProcessInfo.processInfo.arguments.contains("-ui-mock-no-module")
    func info(host: String) async throws -> ModuleInfo {
        if failSearch { throw URLError(.notConnectedToInternet) }
        let mode = configured ? "STA" : "AP"
        return try JSONDecoder().decode(ModuleInfo.self, from: Data("{\"hostname\":\"ESP32\",\"wifiMode\":\"\(mode)\"}".utf8))
    }
    func status(host: String) async throws -> HeaterStatus {
        try JSONDecoder().decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":100,"mode":"AUTO"}"#.utf8))
    }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        if path == "/api/wifi" { configured = query.first(where: { $0.name == "pass" })?.value == "correct-password" }
        if path == "/api/pair/auto" { return Data("V2 Paired".utf8) }
        return Data("OK".utf8)
    }
}
#endif
