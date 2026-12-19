import SwiftUI

/// Shared layout only. The demo supplies local actions, never a device or a transport.
struct DashboardPanel<Notice: View, Power: View>: View {
    let layout: DashboardLayout
    let deviceName: String
    let state: String
    let online: Bool
    let local: Bool
    let climate: DashboardClimate
    let exchanger: String?
    let controls: DashboardAdjustment
    let grid: DashboardGrid
    let voltage: String?
    let error: String?
    let back: () -> Void
    let settings: () -> Void
    var screens: (() -> Void)? = nil
    var attach: (() -> Void)? = nil
    @ViewBuilder let notice: () -> Notice
    @ViewBuilder let power: () -> Power

    var body: some View {
        VStack(spacing: 0) {
            DashboardHeader(layout: layout, deviceName: deviceName, back: back, settings: settings, screens: screens)
            AdaptiveVerticalScroll {
                VStack(spacing: 0) {
                    notice()
                    DashboardStatusLine(layout: layout, state: state, online: online, local: local, attach: attach)
                    DashboardClimateView(layout: layout, climate: climate)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("ambientTemperatureCard")
                        .modifier(DashboardRefreshAction())
                    HeatExchangerCard(layout: layout, value: exchanger ?? "Нет данных", hasData: exchanger != nil)
                        .padding(.top, 13 * layout.y)
                    controls
                    grid
                    DashboardFooter(layout: layout, voltage: voltage ?? "— В", error: error ?? "Нет данных")
                        .padding(.top, 20 * layout.y)
                }.padding(.horizontal, layout.inset)
            }
            power().padding(.horizontal, layout.inset)
                .padding(.top, 33 * layout.y).padding(.bottom, layout.bottom)
        }
        .foregroundStyle(.white)
        .background { DashboardBackdrop().ignoresSafeArea() }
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
