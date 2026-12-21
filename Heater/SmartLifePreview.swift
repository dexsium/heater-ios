import Foundation

extension SmartLifeStore {
    static func forDeviceList() -> SmartLifeStore {
        #if DEBUG && targetEnvironment(simulator)
        let flags = ProcessInfo.processInfo.arguments
        if flags.contains("-ui-smartlife") && flags.contains("-ui-test-empty") {
            return SmartLifeStore(vault: SmartLifePreviewVault()) { _ in SmartLifePreviewClient() }
        }
        #endif
        return SmartLifeStore()
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct SmartLifePreviewVault: SmartLifeSaving {
    func load() throws -> SmartLifeLink? {
        SmartLifeLink(account: SmartLifeAccount(region: .centralEurope, clientID: "preview",
                                                secret: "example", uid: "preview"), namespace: UUID())
    }
    func save(_ link: SmartLifeLink) throws {}
    func forget() throws {}
    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice] { [] }
    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink) {}
}

private struct SmartLifePreviewClient: SmartLifeServing {
    func devices() async throws -> [SmartLifeDevice] {
        [SmartLifeDevice(id: "previewSensor", name: "Датчик в гостиной", category: "wsdcg", online: true,
                         productName: "Температура и влажность", status: []),
         SmartLifeDevice(id: "previewPlug", name: "Розетка в гараже", category: "cz", online: true,
                         productName: "Умная розетка", status: []),
         SmartLifeDevice(id: "previewDoor", name: "Входная дверь", category: "mcs", online: false,
                         productName: "Датчик открытия", status: [])]
    }
    func status(id: String) async throws -> [SmartLifeStatus] {
        if id == "previewPlug" { return [.init(code: "switch", value: .bool(true))] }
        if id == "previewDoor" { return [.init(code: "doorcontact_state", value: .bool(false))] }
        return [.init(code: "va_temperature", value: .number(213)),
                .init(code: "va_humidity", value: .number(46)),
                .init(code: "battery_percentage", value: .number(87))]
    }
    func specifications(id: String) async throws -> [SmartLifeSpecification] {
        [.init(code: "va_temperature", values: #"{"scale":1,"unit":"℃"}"#),
         .init(code: "va_humidity", values: #"{"scale":0,"unit":"%"}"#),
         .init(code: "battery_percentage", values: #"{"scale":0,"unit":"%"}"#)]
    }
}
#endif
