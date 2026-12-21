import AppKit
import SwiftUI

// Render the actual SwiftUI views with synthetic inputs, without a phone or network.
@main struct DashboardSamples {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(atPath: "Preview", withIntermediateDirectories: true)
        try checkLoadingBackgrounds()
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
        let omsk = DashboardWeather(temperature: "−17 °C", place: "Омск",
                                    symbol: "cloud.snow", condition: "Снег")
        try sample("WeatherOmsk", CGSize(width: 426, height: 830), running: true, manual: true,
                   missing: true, weather: omsk)
        try sample("WeatherLargeText", CGSize(width: 430, height: 839), running: true, manual: true,
                   missing: true, weather: omsk, textSize: .xxxLarge)
        try sample("WeatherCompact", CGSize(width: 375, height: 647), degrees: -5,
                   recording: "Запись V1 · 02:59", weather: DashboardWeather(
                    temperature: "−17 °C", place: "Петропавловск-Камчатский",
                    symbol: "cloud.snow", condition: "Снег", stale: true))
        try sample("WeatherChoose", CGSize(width: 393, height: 759), weather: DashboardWeather())
        try sample("WeatherUnavailable", CGSize(width: 393, height: 759), weather: DashboardWeather(place: "Омск"))
    }

    // Check actual pixels during a compact loading/error state, before a
    // full-width card exists. A black navigation surface must never peek out.
    @MainActor static func checkLoadingBackgrounds() throws {
        for width in [320, 393, 430] {
            for label in ["…", "Получаем данные о топливе", "Нет связи"] {
                let page = Text(label).padding(16).heaterPageBackground()
                    .frame(width: CGFloat(width), height: 640).background(Color.black)
                let renderer = ImageRenderer(content: page)
                renderer.scale = 1
                guard let image = renderer.cgImage else { throw CocoaError(.fileReadUnknown) }
                let bitmap = NSBitmapImageRep(cgImage: image)
                for x in [2, width - 3] {
                    for y in [2, 320, 637] {
                        guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              pixel.alphaComponent > 0.98 && pixel.blueComponent > pixel.redComponent else {
                            throw NSError(domain: "PageBackground", code: width, userInfo: [
                                NSLocalizedDescriptionKey: "Missing backdrop at \(x),\(y) with \(label)"
                            ])
                        }
                    }
                }
            }
        }
        print("Full-width backgrounds verified at 320, 393 and 430 points")
    }

    @MainActor static func sample(_ name: String, _ size: CGSize, running: Bool = false,
                                  manual: Bool = false, missing: Bool = false, cold: Bool = false, degrees: Double = 10,
                                  recording: String? = nil, weather: DashboardWeather? = nil,
                                  textSize: DynamicTypeSize = .large) throws {
        let layout = DashboardLayout(size: size, recording: recording != nil)
        let reference = weather != nil && running && manual
        let sensor = ControllerClimate(temperature: cold ? -18.5 : degrees, humidity: cold ? 89.6 : 46, ageMs: 0)
        let climate = DashboardClimate(controller: missing ? nil : sensor, room: reference ? 16 : (cold || missing ? -12 : 0))
        let controls = DashboardAdjustment(
            layout: layout, automatic: running ? !manual : nil, standby: !running,
            value: reference ? "H6" : (running ? (manual ? "H3" : "24 °C") : "—"),
            enabled: running, decrease: running, increase: running && !reference, choose: { _ in }, change: { _ in }
        )
        let grid = DashboardGrid(layout: layout, pump: running ? .fuel : .standby,
                                 fan: running ? .running : .standby, glowPlug: .standby, purge: .standby)
        let view = DashboardPanel(
            layout: layout, deviceName: "Демо", state: running ? "Работает" : "В режиме ожидания",
            online: true, local: false, climate: climate, exchanger: reference ? "230 °C" : (running ? "226 °C" : nil),
            controls: controls, grid: grid, voltage: reference ? "12,0 В" : (running ? "12,6 В" : "13,0 В"),
            fault: .clear, openFaultGuide: {}, back: {}, settings: {}, openHistory: {},
            recordingText: recording, notice: { EmptyView() },
            power: {
                Button(running ? "Остановить отопитель" : "Запустить отопитель") {}
                    .buttonStyle(DashboardPowerStyle(layout: layout, stop: running))
            }, weather: weather
        )
        .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, textSize)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: URL(fileURLWithPath: "Preview/\(name).png"))
    }
}
