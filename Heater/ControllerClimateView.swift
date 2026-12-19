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
        VStack(spacing: 19 * v) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Наш пульт").font(.system(size: 38 * u, weight: .bold))
                    .padding(.leading, 36 * u).frame(height: 78 * v)
                HStack(spacing: 0) {
                    Text(verbatim: climate.controllerTemperature)
                        .font(.system(size: 132 * min(u, 1.27 * v), weight: .bold)).tracking(-3 * u)
                        .lineLimit(1).minimumScaleFactor(0.48)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(height: 149 * v)
                        .padding(.leading, 35 * u).padding(.trailing, 16 * u)
                        .frame(width: 516 * u, alignment: .leading)
                        .accessibilityLabel("Температура у пульта")
                        .accessibilityValue(climate.controller == nil ? "Нет данных" : climate.controllerTemperature)
                        .accessibilityIdentifier("controllerTemperature")
                    Rectangle().fill(Color.white.opacity(0.76)).frame(width: max(0.5, u), height: 149 * v)
                    VStack(spacing: 6 * v) {
                        HStack(spacing: 23 * u) {
                            Image(systemName: "drop").font(.system(size: 66 * u))
                            Text(verbatim: humidity).font(.system(size: 63 * u, weight: .bold))
                                .lineLimit(1).minimumScaleFactor(0.55)
                        }
                        Text("Влажность").font(.system(size: 35 * u)).foregroundStyle(DashboardLayout.hint)
                    }.padding(.horizontal, 18 * u).frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Влажность у пульта")
                        .accessibilityValue(climate.controller == nil ? "Нет данных" : climate.controllerHumidity)
                        .accessibilityIdentifier("controllerHumidity")
                }.frame(height: 149 * v)
            }.frame(height: 262 * v, alignment: .top)
                .background(Color(white: 0.098), in: RoundedRectangle(cornerRadius: layout.radius))

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4 * v) {
                    Text("Штатный пульт").font(.system(size: 37 * u, weight: .bold))
                    Text("Датчик отопителя").font(.system(size: 31 * u))
                        .foregroundStyle(DashboardLayout.hint)
                }
                Spacer(minLength: 0)
                Text(verbatim: climate.roomTemperature)
                    .font(.system(size: 66 * u, weight: .bold))
                    .accessibilityLabel("Температура в помещении от отопителя")
                    .accessibilityValue(climate.room == nil ? "Нет данных" : climate.roomTemperature)
                    .accessibilityIdentifier("heaterAmbientTemperature")
            }.lineLimit(1).minimumScaleFactor(0.6).padding(.leading, 45 * u).padding(.trailing, 38 * u)
                .frame(height: 135 * v)
                .background(DashboardLayout.graphite, in: RoundedRectangle(cornerRadius: layout.radius))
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
