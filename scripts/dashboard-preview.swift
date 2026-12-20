import AppKit
import SwiftUI

// Render the actual SwiftUI views with synthetic inputs, without a phone or network.
@main struct DashboardSamples {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(atPath: "Preview", withIntermediateDirectories: true)
        try sample("Portrait", CGSize(width: 443.5, height: 798))
        try sample("Recording", CGSize(width: 430, height: 839), running: true, recording: "Запись V1 · 02:59")
        try sample("RecordingCompact", CGSize(width: 375, height: 647), recording: "Сохраняем запись V1…")
        try sample("Standby", CGSize(width: 430, height: 839))
        try sample("Comfort", CGSize(width: 430, height: 839), degrees: 22)
        try sample("Warm", CGSize(width: 430, height: 839), degrees: 30)
        try sample("Running", CGSize(width: 430, height: 839), running: true)
        try sample("Power", CGSize(width: 393, height: 759), running: true, manual: true)
        try sample("NoSensor", CGSize(width: 375, height: 647), missing: true)
        try sample("Frost", CGSize(width: 430, height: 839), degrees: -5)
        try sample("Cold", CGSize(width: 390, height: 763), cold: true)
    }

    @MainActor static func sample(_ name: String, _ size: CGSize, running: Bool = false,
                                  manual: Bool = false, missing: Bool = false, cold: Bool = false, degrees: Double = 10,
                                  recording: String? = nil) throws {
        let layout = DashboardLayout(size: size, recording: recording != nil)
        let sensor = ControllerClimate(temperature: cold ? -18.5 : degrees, humidity: cold ? 89.6 : 46, ageMs: 0)
        let climate = DashboardClimate(controller: missing ? nil : sensor, room: cold || missing ? -12 : 0)
        let controls = DashboardAdjustment(
            layout: layout, automatic: running ? !manual : nil, standby: !running,
            value: running ? (manual ? "H3" : "24 °C") : "—",
            enabled: running, decrease: running, increase: running, choose: { _ in }, change: { _ in }
        )
        let grid = DashboardGrid(layout: layout, pump: running ? .fuel : .standby,
                                 fan: running ? .running : .standby, glowPlug: .standby, purge: .standby)
        let view = DashboardPanel(
            layout: layout, deviceName: "Демо", state: running ? "Работает" : "В режиме ожидания",
            online: true, local: false, climate: climate, exchanger: running ? "226 °C" : nil,
            controls: controls, grid: grid, voltage: running ? "12,6 В" : "13,0 В",
            fault: .clear, openFaultGuide: {}, back: {}, settings: {}, openHistory: {},
            recordingText: recording, notice: { EmptyView() },
            power: {
                Button(running ? "Остановить отопитель" : "Запустить отопитель") {}
                    .buttonStyle(DashboardPowerStyle(layout: layout, stop: running))
            }
        )
        .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: URL(fileURLWithPath: "Preview/\(name).png"))
    }
}
