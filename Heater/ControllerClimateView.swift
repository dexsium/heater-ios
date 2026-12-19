import SwiftUI

struct DashboardClimateView: View {
    let layout: DashboardLayout
    let climate: DashboardClimate
    let exchanger: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openHistory: (() -> Void)?

    var body: some View {
        let u = layout.x
        let v = layout.y
        let scale = min(u, 1.07 * v)
        HStack(spacing: 0) {
            Button { openHistory?() } label: {
                sensor(scale).contentShape(Circle())
            }.buttonStyle(.plain).disabled(openHistory == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Наш пульт. История измерений")
                .accessibilityValue(Text(climate.controller == nil ? "Нет данных" :
                    climate.controllerTemperature + ", " + climate.controllerHumidity))
                .accessibilityIdentifier("openMeasurementHistory")
                .frame(width: 524 * u).offset(x: -6 * u)
            Rectangle().fill(DashboardLayout.rule).frame(width: max(0.5, u), height: 321 * v)
                .offset(y: -34 * v)
            VStack(alignment: .leading, spacing: 0) {
                Text("Штатный пульт").font(.system(size: 28 * scale))
                Text(verbatim: climate.roomTemperature).font(.system(size: 47 * scale, weight: .bold))
                    .padding(.top, 10 * v)
                    .accessibilityLabel("Температура в помещении от отопителя")
                    .accessibilityValue(climate.room == nil ? "Нет данных" : climate.roomTemperature)
                    .accessibilityIdentifier("heaterAmbientTemperature")
                Rectangle().fill(DashboardLayout.rule).frame(height: max(0.5, u)).padding(.vertical, 30 * v)
                VStack(alignment: .leading, spacing: 6 * v) {
                    Text("Температура\nтеплообменника").font(.system(size: 28 * scale)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(exchanger ?? "Нет данных").font(.system(size: 40 * scale, weight: .bold))
                        .accessibilityIdentifier("heatExchangerValue")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Температура теплообменника")
                .accessibilityValue(exchanger ?? "Нет данных")
                .accessibilityIdentifier("heatExchangerCard")
            }.lineLimit(1).minimumScaleFactor(0.68)
                .padding(.leading, 48 * u).padding(.trailing, 14 * u)
                .offset(y: -34 * v)
        }.frame(height: 510 * v)
    }

    private func sensor(_ s: CGFloat) -> some View {
        let blend = DialColors(climate.controller?.temperature)
        let color = blend.rim
        let core = blend.core
        let edge = blend.edge
        let humidity = climate.controllerHumidity.replacingOccurrences(of: ",0 %", with: "%")
            .replacingOccurrences(of: " %", with: "%")
        return VStack(spacing: 0) {
            Text(verbatim: climate.controllerTemperature)
                .font(.system(size: 80 * s, weight: .bold)).tracking(-1 * s)
                .lineLimit(1).minimumScaleFactor(0.55).frame(width: 315 * s, height: 90 * s)
            Text("Наш пульт").font(.system(size: 29 * s)).frame(height: 39 * s)
            Rectangle().fill(DashboardLayout.rule).frame(width: 280 * s, height: max(0.5, s))
                .padding(.vertical, 18 * s)
            HStack(spacing: 22 * s) {
                Image(systemName: "drop").font(.system(size: 47 * s))
                    .foregroundStyle(Color(red: 0.28, green: 0.7, blue: 1))
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text("Влажность").font(.system(size: 26 * s))
                    Text(verbatim: humidity).font(.system(size: 46 * s, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.64)
                }
            }.frame(width: 250 * s)
        }
        .offset(y: 11 * s)
        .frame(width: 382 * s, height: 382 * s)
        .background {
            Circle().fill(RadialGradient(colors: [core, core, edge],
                                         center: .center, startRadius: 0, endRadius: 205 * s))
            Circle().fill(LinearGradient(colors: [color.opacity(0.12), .clear, .clear, color.opacity(0.10)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(color, lineWidth: 3.2 * s)
                .shadow(color: color.opacity(0.48), radius: 11 * s)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: blend)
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

private extension DialColors {
    typealias RGB = (Double, Double, Double)
    func tint(_ c: RGB, _ g: RGB, _ w: RGB, missing: Color) -> Color {
        guard cool + comfortable + warm > 0 else { return missing }
        return Color(red: c.0 * cool + g.0 * comfortable + w.0 * warm,
                     green: c.1 * cool + g.1 * comfortable + w.1 * warm,
                     blue: c.2 * cool + g.2 * comfortable + w.2 * warm)
    }
    var rim: Color {
        tint((0.36, 0.90, 1), (0.19, 0.89, 0.61), (1, 0.46, 0.29), missing: .gray)
    }
    var core: Color {
        tint((0.04, 0.11, 0.18), (0.025, 0.11, 0.10), (0.16, 0.07, 0.06), missing: Color(white: 0.10))
    }
    var edge: Color {
        tint((0.075, 0.24, 0.34), (0.035, 0.22, 0.18), (0.34, 0.15, 0.12), missing: Color(white: 0.18))
    }
}
