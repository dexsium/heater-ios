import Foundation

@main
struct CheckDeviceTelemetry {
    static func main() throws {
        let custom = "https://example.com"
        for origin in CloudDefaults.previousAccounts {
            let item = SavedDevice(name: "Гараж", host: "192.0.2.10", cloudDeviceID: "device-one", cloudBaseURL: origin, moduleID: "0123456789AB", enteredSSID: "test")
            var values = [item, SavedDevice(name: "Локальный", host: "192.0.2.11"),
                          SavedDevice(name: "Личный", host: "192.0.2.12", cloudBaseURL: custom)]
            precondition(CloudDefaults.migrateDevices(&values))
            precondition(!CloudDefaults.migrateDevices(&values))
            precondition(values[0].id == item.id && values[0].cloudDeviceID == item.cloudDeviceID)
            precondition(values[0].moduleID == item.moduleID && values[0].enteredSSID == item.enteredSSID)
            precondition(values[0].cloudBaseURL == CloudDefaults.address)
            precondition(values[1].cloudBaseURL == nil && values[2].cloudBaseURL == custom)
            precondition(CloudDefaults.migrated(origin + "other") == origin + "other")
        }
        print("Migration passed")
        let decoder = JSONDecoder()
        func cloud(_ json: String) throws -> HeaterStatus {
            try decoder.decode(CloudDeviceStatus.self, from: Data(json.utf8)).onlineReading()
        }
        let first = try cloud(#"{"online":true,"state":null,"radioValid":false,"sht31":{"temperature":-3.4,"humidity":0,"ageMs":500}}"#)
        precondition(!first.stablePower && first.validCaseTemperature == nil && first.ambient == nil)
        precondition(first.controllerClimate?.temperature == -3.4)
        precondition(first.controllerClimate?.humidity == 0)
        precondition(first.controllerClimate?.isFresh(after: 14.5) == false)
        let unpaired = DashboardClimate(status: first)
        precondition(unpaired.roomTemperature == "—")
        precondition(unpaired.controllerTemperature == "-3,4 °C" && unpaired.controllerHumidity == "0,0 %")
        let empty = DashboardClimate(status: nil)
        precondition(empty.controllerTemperature == "—" && empty.controllerHumidity == "—" && empty.roomTemperature == "—")
        let controllerAbsent = #"{"online":true,"state":"RUNNING","radioValid":true,"radioAgeMs":20,"version":"V2","ambient":9}"#
        let valid = #"{"online":true,"state":"OFF","radioValid":true,"radioAgeMs":1,"version":"V2","case":126,"ambient":9,"sht31":{"temperature":0,"humidity":100,"ageMs":5}}"#
        for viaCloud in [false, true] {
            func card(_ json: String) throws -> DashboardClimate {
                let reading = try viaCloud ? cloud(json) : decoder.decode(HeaterStatus.self, from: Data(json.utf8))
                return DashboardClimate(status: reading)
            }
            let before = try card(controllerAbsent)
            precondition(before.controllerTemperature == "—" && before.controllerHumidity == "—")
            precondition(before.roomTemperature == "9 °C")
            let attached = try card(valid)
            precondition(attached.controllerTemperature == "0,0 °C" && attached.controllerHumidity == "100,0 %")
            precondition(attached.roomTemperature == before.roomTemperature)
            let stale = try card(valid.replacingOccurrences(of: #""radioAgeMs":1"#, with: #""radioAgeMs":30000"#))
            precondition(stale.roomTemperature == "—" && stale.controllerHumidity == attached.controllerHumidity)
            for field in ["null", "true", "128", "-129", "1.5", #""error""#] {
                let malformed = try card(valid.replacingOccurrences(of: #""ambient":9"#, with: #""ambient":\#(field)"#))
                precondition(malformed.roomTemperature == "—" && malformed.controllerHumidity == attached.controllerHumidity)
            }
            let zero = try card(valid.replacingOccurrences(of: #""ambient":9"#, with: #""ambient":0"#))
            precondition(zero.roomTemperature == "0 °C")
            let lost = try card(valid.replacingOccurrences(of: #""ageMs":5"#, with: #""ageMs":15000"#))
            precondition(lost.controllerHumidity == "—" && lost.controllerTemperature == "—" && lost.roomTemperature == "9 °C")
            let recovered = try card(valid)
            precondition(recovered.controllerTemperature == attached.controllerTemperature && recovered.roomTemperature == "9 °C")
        }
        print("Split dashboard passed for local and cloud telemetry")
        for sample in [try cloud(valid), try decoder.decode(HeaterStatus.self, from: Data(valid.utf8))] {
            precondition(sample.ambient == 9 && sample.validCaseTemperature == 126 && sample.stablePower)
            precondition(sample.controllerClimate?.temperature == 0 && sample.controllerClimate?.humidity == 100)
        }
        for value in ["null", "true", "{}", #"{"temperature":-99,"humidity":0,"ageMs":0}"#,
                      #"{"temperature":20,"humidity":101,"ageMs":0}"#, #"{"temperature":0,"humidity":0,"ageMs":15000}"#] {
            let invalid = try cloud(#"{"online":true,"state":"RUNNING","radioValid":true,"radioAgeMs":3,"sht31":\#(value)}"#)
            precondition(invalid.controllerClimate == nil && invalid.stablePower)
        }
        do {
            _ = try cloud(#"{"online":false,"state":null}"#)
            preconditionFailure("Offline controller unexpectedly accepted")
        } catch DeviceConnectionIssue.offline { }
        print("Online, offline, RF-independent climate, invalid data and freshness passed")
    }
}
