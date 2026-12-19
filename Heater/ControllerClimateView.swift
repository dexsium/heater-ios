import SwiftUI

struct DashboardClimateView: View {
    let layout: DashboardLayout
    let climate: DashboardClimate

    private var humidity: String {
        climate.controllerHumidity.replacingOccurrences(of: ",0 %", with: "%")
            .replacingOccurrences(of: " %", with: "%")
    }

    var body: some View {
        let u = layout.x
        let v = layout.y
        VStack(spacing: 13 * v) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Наш пульт").tracking(0.7 * u).font(.system(size: 38 * u, weight: .bold))
                    .padding(.leading, 36 * u).frame(height: 67 * v)
                HStack(spacing: 0) {
                    Text(verbatim: climate.controllerTemperature)
                        .font(.system(size: 121 * min(u, 1.16 * v), weight: .bold)).tracking(-1 * u)
                        .lineLimit(1).minimumScaleFactor(0.48)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(height: 122 * v)
                        .padding(.leading, 42 * u).padding(.trailing, 16 * u)
                        .frame(width: 514 * u, alignment: .leading)
                        .accessibilityLabel("Температура у пульта")
                        .accessibilityValue(climate.controller == nil ? "Нет данных" : climate.controllerTemperature)
                        .accessibilityIdentifier("controllerTemperature")
                    Rectangle().fill(Color.white.opacity(0.9)).frame(width: max(0.5, u), height: 122 * v)
                    VStack(spacing: 4 * v) {
                        HStack(spacing: 28 * u) {
                            Image(systemName: "drop").font(.system(size: 61 * u))
                            Text(verbatim: humidity).font(.system(size: 59 * u, weight: .bold))
                                .lineLimit(1).minimumScaleFactor(0.55)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(height: 63 * v)
                        Text("Влажность").font(.system(size: 34 * u)).foregroundStyle(DashboardLayout.hint)
                    }.padding(.horizontal, 18 * u).frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Влажность у пульта")
                        .accessibilityValue(climate.controller == nil ? "Нет данных" : climate.controllerHumidity)
                        .accessibilityIdentifier("controllerHumidity")
                }.frame(height: 122 * v)
            }.frame(height: 218 * v, alignment: .top)
                .background { DashboardGlass(layout: layout) }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4 * v) {
                    Text("Штатный пульт").tracking(0.8 * u).font(.system(size: 36 * u, weight: .bold))
                    Text("Датчик отопителя").font(.system(size: 31 * u))
                        .foregroundStyle(DashboardLayout.hint)
                }
                Spacer(minLength: 0)
                Text(verbatim: climate.roomTemperature)
                    .font(.system(size: 63 * u, weight: .bold))
                    .accessibilityLabel("Температура в помещении от отопителя")
                    .accessibilityValue(climate.room == nil ? "Нет данных" : climate.roomTemperature)
                    .accessibilityIdentifier("heaterAmbientTemperature")
            }.lineLimit(1).minimumScaleFactor(0.6).padding(.leading, 48 * u).padding(.trailing, 38 * u)
                .frame(height: 112 * v)
                .background { DashboardGlass(layout: layout) }
        }
    }
}

struct ControllerClimateDiagnostics: View {
    let status: HeaterStatus?
    var body: some View {
        Section("Датчик пульта GY-SHT31-D") {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if let reading = status?.controllerClimate {
                    VStack(spacing: 10) {
                        LabeledContent("Температура", value: reading.temperatureText)
                        Divider()
                        LabeledContent("Влажность", value: reading.humidityText)
                    }
                } else {
                    Text("Нет данных с датчика").foregroundStyle(.secondary)
                }
            }
        }
    }
}
