import SwiftUI

/// Room and controller readings share a card, but never substitute for each other.
struct DashboardClimateView: View {
    let climate: DashboardClimate
    @ScaledMetric(relativeTo: .largeTitle) private var temperatureSize: CGFloat = 44
    private let amber = Color(red: 1, green: 0.70, blue: 0.41)
    private let water = Color(red: 0.50, green: 0.81, blue: 1.0)

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 4) {
            GridRow {
                Text("Пульт")
                    .frame(minWidth: 0, maxWidth: .infinity)
                Text("Отопитель")
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)

            GridRow {
                temperature(climate.controllerTemperature, available: climate.controller != nil,
                            label: "Температура у пульта", id: "controllerTemperature")
                temperature(climate.roomTemperature, available: climate.room != nil,
                            label: "Температура в помещении от отопителя", id: "heaterAmbientTemperature")
            }

            GridRow {
                HStack(spacing: 5) {
                    Image(systemName: "drop.fill").font(.subheadline)
                    Text(verbatim: climate.controllerHumidity)
                        .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                }
                .foregroundStyle(climate.controller == nil ? Color.secondary : water)
                .frame(minWidth: 0, maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Влажность у пульта")
                .accessibilityValue(climate.controller == nil ? "Нет данных" : climate.controllerHumidity)
                .accessibilityIdentifier("controllerHumidity")

                Text("В помещении")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .overlay {
            Rectangle().fill(Color.white.opacity(0.15))
                .frame(width: 1).padding(.vertical, 2)
                .accessibilityHidden(true)
        }
        .padding(.top, 4)
    }

    private func temperature(_ value: String, available: Bool, label: String, id: String) -> some View {
        Text(verbatim: value)
            .font(.system(size: temperatureSize, weight: .bold))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
            .foregroundStyle(available ? amber : Color.secondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 0, maxWidth: .infinity)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(available ? value : "Нет данных")
            .accessibilityIdentifier(id)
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
