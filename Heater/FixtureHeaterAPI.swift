#if DEBUG
import Foundation

// Used only with the explicit UI-test launch argument; never talks to a network.
actor FixtureHeaterAPI: HeaterAPI {
    private var configured = ProcessInfo.processInfo.arguments.contains("-ui-mock-already-network")
    private let failSearch = ProcessInfo.processInfo.arguments.contains("-ui-mock-no-module")
    private let pairTimeout = ProcessInfo.processInfo.arguments.contains("-ui-mock-pair-timeout")
    func info(host: String) async throws -> ModuleInfo {
        if failSearch { throw URLError(.notConnectedToInternet) }
        let mode = configured ? "STA" : "AP"
        return try JSONDecoder().decode(ModuleInfo.self, from: Data("{\"hostname\":\"ESP32\",\"wifiMode\":\"\(mode)\"}".utf8))
    }
    func status(host: String) async throws -> HeaterStatus {
        let valid = pairTimeout ? "false" : "true"
        return try JSONDecoder().decode(HeaterStatus.self, from: Data("{\"state\":\"OFF\",\"version\":\"V2\",\"radioValid\":\(valid),\"radioAgeMs\":100,\"mode\":\"AUTO\"}".utf8))
    }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        if path == "/api/wifi" { configured = query.first(where: { $0.name == "pass" })?.value == "correct-password" }
        if path == "/api/pair/auto" { return Data("V2 Paired".utf8) }
        return Data("OK".utf8)
    }
}
#endif
