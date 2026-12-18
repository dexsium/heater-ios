import SwiftUI

struct ControllerClimateRow: View {
    let reading: ControllerClimate
    private let amber = Color(red: 1, green: 0.70, blue: 0.41)

    private var values: some View {
        Group {
            Label(reading.temperatureText, systemImage: "thermometer.medium")
                .foregroundStyle(amber)
            Label(reading.humidityText, systemImage: "drop")
                .foregroundStyle(Color(red: 0.50, green: 0.81, blue: 1.0))
        }
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        VStack(spacing: 8) {
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    Text("У пульта").font(.subheadline).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 0)
                    values
                }
                VStack(spacing: 6) {
                    Text("У пульта").font(.subheadline).foregroundStyle(.secondary)
                    values
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Датчик пульта")
        .accessibilityValue("Температура \(reading.temperatureText), влажность \(reading.humidityText)")
        .accessibilityIdentifier("controllerClimate")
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
