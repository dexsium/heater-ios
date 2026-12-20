#if DEBUG
import Foundation

// Used only with the explicit UI-test launch argument; never talks to a network.
actor FixtureHeaterAPI: HeaterAPI {
    private var statusCount = 0
    private var pulled = false
    private var sensorAttached = false
    func attachSensor() { sensorAttached = true }
    func simulateNewReading() { pulled = true }
    private var configured = ProcessInfo.processInfo.arguments.contains("-ui-mock-already-network")
    private var attempted = false
    private let failSearch = ProcessInfo.processInfo.arguments.contains("-ui-mock-no-module")
    private let pairTimeout = ProcessInfo.processInfo.arguments.contains("-ui-mock-pair-timeout")
    private let noModule = ProcessInfo.processInfo.arguments.contains("-ui-mock-offline")
    func info(host: String) async throws -> ModuleInfo {
        if failSearch { throw URLError(.notConnectedToInternet) }
        let mode = configured ? "STA" : "AP"
        var data: [String: Any] = ["hostname": "ESP32", "wifiMode": mode, "wifiScan": true, "version": "1.3.1", "firmwareBuild": 20, "moduleID": "112233AABBCC", "radioApi": 1]
        if configured { data["wifiSSID"] = "Garage" }
        if attempted && !configured { data["wifiError"] = "auth" }
        return try JSONDecoder().decode(ModuleInfo.self, from: JSONSerialization.data(withJSONObject: data))
    }
    func status(host: String) async throws -> HeaterStatus {
        if noModule { throw URLError(.notConnectedToInternet) }
        statusCount += 1
        let arguments = ProcessInfo.processInfo.arguments
        #if targetEnvironment(simulator)
        if arguments.contains("-ui-settings-preview") && arguments.contains("-ui-mock-stale") {
            let json = #"{"state":"UNKNOWN","version":"V1","radioValid":false,"radioAgeMs":30100}"#
            return try JSONDecoder().decode(HeaterStatus.self, from: Data(json.utf8))
        }
        if WeatherSample.preview {
            let json = #"{"state":"RUNNING","version":"V1","radioValid":true,"radioAgeMs":100,"mode":"MANUAL","ambient":16,"case":230,"voltage":12.0,"v1Page":44,"powerLevel":6,"v1Control":true,"v1AgeMs":{"control":60,"ambient":70,"heat":30,"voltage":120},"errorName":"NORMAL"}"#
            return try JSONDecoder().decode(HeaterStatus.self, from: Data(json.utf8))
        }
        #endif
        let recovering = arguments.contains("-ui-mock-recovers") && statusCount <= 4
        let valid = pairTimeout || arguments.contains("-ui-mock-stale") || recovering ? "false" : "true"
        let state = arguments.contains("-ui-mock-running") ? "RUNNING" : arguments.contains("-ui-mock-cooling") ? "COOLING" : arguments.contains("-ui-mock-starting") ? "STARTUP" : "OFF"
        let mode = arguments.contains("-ui-mock-power-mode") ? "MANUAL" : "AUTO"
        let hasSensor = arguments.contains("-ui-mock-climate") ||
            (arguments.contains("-ui-mock-attach-climate") && sensorAttached)
        let sensor = hasSensor ? #","sht31":{"temperature":-3.4,"humidity":52.6,"ageMs":100}"# : ""
        let radio = #","radio":{"chip":"ready","revision":20,"paired":true,"searching":false,"rssi":-64,"wifiRssi":-51,"drops":2,"recoveries":2}"#
        return try JSONDecoder().decode(HeaterStatus.self, from: Data("{\"state\":\"\(state)\",\"version\":\"V2\",\"radioValid\":\(valid),\"radioAgeMs\":100,\"mode\":\"\(mode)\",\"ambient\":9,\"case\":\(pulled ? 87 : 126),\"voltage\":12.6,\"setpoint\":35,\"pump\":3.2,\"errorName\":\"NORMAL\"\(radio)\(sensor)}".utf8))
    }
    func radioPost(host: String, path: String, fields: [String: String]) async throws -> Data {
        if path.hasSuffix("/cancel") { return Data(#"{"phase":"cancelled","protocol":"V2"}"#.utf8) }
        return Data(#"{"phase":"listening","protocol":"V2"}"#.utf8)
    }
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data {
        if path == "/api/wifi/networks" { return Data("{\"networks\":[\"Garage\"]}".utf8) }
        if path == "/api/wifi" { configured = query.first(where: { $0.name == "pass" })?.value == "correct-password" }
        if path == "/api/v1/radio/pair" {
            if pairTimeout {
                try await Task.sleep(for: .seconds(2))
                return Data(#"{"phase":"no_reply","protocol":"V2"}"#.utf8)
            }
            return Data(#"{"phase":"paired","protocol":"V2"}"#.utf8)
        }
        if path == "/api/pair/auto" { return Data("V2 Paired".utf8) }
        return Data("OK".utf8)
    }
    func configureWiFi(host: String, ssid: String, password: String, deviceName: String) async throws {
        attempted = true
        configured = password == "correct-password"
    }
}
#endif
