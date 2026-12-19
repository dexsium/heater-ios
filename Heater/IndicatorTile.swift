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
        let v = layout.y
        VStack(spacing: 0) {
            Text("Работа отопителя")
                .font(.system(size: 42 * u, weight: .bold))
                .padding(.leading, 16 * u).padding(.top, 7 * v)
                .frame(maxWidth: .infinity, minHeight: 110 * v, alignment: .leading)
            HStack(spacing: 16 * u) {
                tile("Насос", .pump, pump, "fuelpump", 132)
                tile("Вентилятор", .fan, fan, "fan", 103)
                tile("Свеча накала", .glowPlug, glowPlug, "bolt", 108)
            }.frame(height: 206 * v)
            HStack(spacing: 14 * u) {
                if let togglePriming {
                    Button(action: togglePriming) {
                        tile("Прокачка топлива", .priming, priming ? .running : .standby, "priming", 100)
                    }.buttonStyle(.plain).frame(maxWidth: .infinity)
                        .accessibilityLabel("Прокачка топлива")
                        .accessibilityValue(priming ? "Демо · работает" : "Демо · выключена")
                        .accessibilityIdentifier("demoPriming")
                        .accessibilityHint("Переключить анимацию прокачки в демо")
                } else {
                    tile("Прокачка топлива", .priming, .notReported, "priming", 100)
                }
                tile("Продувка", .purge, purge, "wind", 108)
            }.frame(height: 201 * v).padding(.top, 18 * v)
        }
    }

    private func tile(_ title: String, _ kind: ComponentIcon.Kind, _ reading: Reading,
                      _ id: String, _ side: CGFloat) -> some View {
        let tint = reading == .fault ? Color.red : (reading.active ? DashboardLayout.orange : Color.white)
        return VStack(spacing: 7 * layout.y) {
            ComponentIcon(kind: kind, active: reading.active, side: side * min(layout.x, 1.13 * layout.y))
                .foregroundStyle(tint)
                .frame(height: 98 * layout.y)
            Text(title).font(.system(size: 32 * layout.x))
                .lineLimit(1).minimumScaleFactor(0.65)
        }.padding(.horizontal, 5 * layout.x).padding(.bottom, 7 * layout.y)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background(DashboardLayout.graphite, in: RoundedRectangle(cornerRadius: layout.radius))
            .opacity(reading == .noData ? 0.61 : 1)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(reading.label).accessibilityIdentifier("component-" + id)
    }
}
