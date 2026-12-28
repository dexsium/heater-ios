import SwiftUI

struct DashboardWeather {
    var temperature: String? = nil
    var place: String? = nil
    var symbol: String = "cloud.sun"
    var condition: String = ""
    var stale: Bool = false
    var loading: Bool = false
}

/// Shared layout only. The demo supplies local actions, never a device or a transport.
struct DashboardPanel<Notice: View, Power: View>: View {
    let layout: DashboardLayout
    var heaterNumber: Int? = nil
    let deviceName: String
    let state: String
    let online: Bool
    let local: Bool
    let climate: DashboardClimate
    let exchanger: String?
    let fuel: DashboardFuel
    let controls: DashboardAdjustment
    let grid: DashboardGrid
    let voltage: String?
    var supplyWarning: SupplyWarning? = nil
    let fault: HeaterFaultState
    let openFaultGuide: () -> Void
    let back: () -> Void
    let settings: () -> Void
    var screens: (() -> Void)? = nil
    var attach: (() -> Void)? = nil
    var openHistory: (() -> Void)? = nil
    var openFuel: (() -> Void)? = nil
    var recordingText: String? = nil
    @ViewBuilder let notice: () -> Notice
    @ViewBuilder let power: () -> Power
    var weather: DashboardWeather? = nil
    var onWeather: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            DashboardHeader(layout: layout, heaterNumber: heaterNumber, deviceName: deviceName, back: back, settings: settings, screens: screens)
            if let recordingText {
                HStack(spacing: 7) {
                    Circle().fill(Color(red: 1, green: 0.36, blue: 0.38))
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(recordingText)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.blue.opacity(0.16), in: Capsule())
                .overlay(Capsule().stroke(DashboardLayout.edge, lineWidth: 0.7))
                .frame(height: DashboardLayout.recordingHeight)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("v1RecordingCountdown")
            }
            AdaptiveVerticalScroll {
                VStack(spacing: 0) {
                    notice()
                    DashboardStatusLine(layout: layout, state: state, online: online, local: local, attach: attach)
                    DashboardClimateView(layout: layout, climate: climate, exchanger: exchanger,
                                         openHistory: openHistory, weather: weather, onWeather: onWeather)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("ambientTemperatureCard")
                        .modifier(DashboardRefreshAction())
                    Button(action: { openFuel?() }) {
                        DashboardFuelCard(layout: layout, fuel: fuel)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.plain)
                        .accessibilityHint("Открыть раздел топлива")
                        .padding(.bottom, layout.fuelGap)
                    controls
                    grid
                    DashboardFooter(layout: layout, voltage: voltage ?? "— В", warning: supplyWarning, fault: fault,
                                    openFaultGuide: openFaultGuide)

                }.padding(.horizontal, layout.inset)
            }
            power().padding(.horizontal, layout.inset)
                .padding(.top, 24 * layout.y).padding(.bottom, layout.bottom)
        }
        .foregroundStyle(.white)
        .heaterPageBackground()
    }
}

private struct DashboardRefreshAction: ViewModifier {
    @Environment(\.refresh) private var refresh
    func body(content: Content) -> some View {
        if let refresh {
            content.accessibilityAction(named: "Обновить состояние") { Task { await refresh() } }
        } else {
            content
        }
    }
}
