import SwiftUI

struct DashboardGrid: View {
    typealias Reading = HeaterIndicators.Reading
    let layout: DashboardLayout
    let pump: Reading
    let fan: Reading
    let glowPlug: Reading
    let purge: Reading
    var priming: Bool = false
    var togglePriming: (() -> Void)? = nil

    var body: some View {
        let u = layout.x
        VStack(spacing: 0) {
            HStack(spacing: 12 * u) {
                Text("Работа отопителя").tracking(0.5 * u)
                    .font(.system(size: 39 * u, weight: .bold)).padding(.leading, 12 * u)
                if pump.isEstimate || fan.isEstimate {
                    Spacer(minLength: 0)
                    Text("≈ Расчёт")
                        .font(.system(size: 26 * u, weight: .medium))
                        .foregroundStyle(Color.cyan)
                        .padding(.trailing, 12 * u)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 114 * layout.y, alignment: .leading)
            HStack(alignment: .top, spacing: 6 * u) {
                tile("Насос", .pump, pump, "fuelpump", 107)
                tile("Вентилятор", .fan, fan, "fan", 77)
                tile("Свеча накала", .glowPlug, glowPlug, "bolt", 85)
                if let togglePriming {
                    Button(action: togglePriming) {
                        tile("Прокачка топлива", .priming, priming ? .running : .standby, "priming", 74)
                    }.buttonStyle(.plain).frame(maxWidth: .infinity)
                        .accessibilityLabel("Прокачка топлива")
                        .accessibilityValue(priming ? "Демо · работает" : "Демо · выключена")
                        .accessibilityIdentifier("demoPriming")
                        .accessibilityHint("Переключить анимацию прокачки в демо")
                } else {
                    tile("Прокачка топлива", .priming, .notReported, "priming", 74)
                }
                tile("Продувка", .purge, purge, "wind", 82)
            }.frame(height: 242 * layout.y, alignment: .top)
        }
    }

    private func tile(_ title: String, _ kind: ComponentIcon.Kind, _ reading: Reading,
                      _ id: String, _ side: CGFloat) -> some View {
        let tint = reading == .fault ? Color.red : Color.white
        let stroke = reading.active ? AnyShapeStyle(DashboardLayout.blue) : AnyShapeStyle(tint)
        let ring = reading.active ? AnyShapeStyle(DashboardLayout.blue)
                                  : AnyShapeStyle(reading == .fault ? Color.red : DashboardLayout.edge)
        let scale = min(layout.x, 1.06 * layout.y)
        return VStack(spacing: 10 * layout.y) {
            ComponentIcon(kind: kind, active: reading.active, side: side * scale)
                .foregroundStyle(stroke)
                .frame(width: 136 * scale, height: 136 * scale)
                .background(Circle().fill(Color.black.opacity(0.08)))
                .overlay(Circle().strokeBorder(ring, lineWidth: 3 * scale))
                .shadow(color: Color.blue.opacity(reading.active ? 0.34 : 0), radius: 9 * scale)
            Text(title.replacingOccurrences(of: " ", with: "\n"))
                .font(.system(size: 26 * scale)).multilineTextAlignment(.center)
                .lineLimit(title.contains(" ") ? 2 : 1).minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
            if let value = reading.componentValue {
                Text(verbatim: value)
                    .font(.system(size: 22 * scale, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.cyan)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }.frame(minWidth: 0, maxWidth: .infinity)
            .opacity(reading == .noData ? 0.61 : 1)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(reading.spokenValue).accessibilityIdentifier("component-" + id)
    }
}
