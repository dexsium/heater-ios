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
            Text("Работа отопителя").tracking(0.8 * u)
                .font(.system(size: 42 * u, weight: .bold))
                .padding(.leading, 16 * u).padding(.top, 1 * v)
                .frame(maxWidth: .infinity, minHeight: 86 * v, alignment: .leading)
            HStack(spacing: 13 * u) {
                tile("Насос", .pump, pump, "fuelpump", 132)
                tile("Вентилятор", .fan, fan, "fan", 94)
                tile("Свеча накала", .glowPlug, glowPlug, "bolt", 108)
            }.frame(height: 166 * v)
            HStack(spacing: 13 * u) {
                if let togglePriming {
                    Button(action: togglePriming) {
                        tile("Прокачка топлива", .priming, priming ? .running : .standby, "priming", 95)
                    }.buttonStyle(.plain).frame(maxWidth: .infinity)
                        .accessibilityLabel("Прокачка топлива")
                        .accessibilityValue(priming ? "Демо · работает" : "Демо · выключена")
                        .accessibilityIdentifier("demoPriming")
                        .accessibilityHint("Переключить анимацию прокачки в демо")
                } else {
                    tile("Прокачка топлива", .priming, .notReported, "priming", 95)
                }
                tile("Продувка", .purge, purge, "wind", 97)
            }.frame(height: 163 * v).padding(.top, 13 * v)
        }
    }

    private func tile(_ title: String, _ kind: ComponentIcon.Kind, _ reading: Reading,
                      _ id: String, _ side: CGFloat) -> some View {
        let tint = reading == .fault ? Color.red : (reading.active ? DashboardLayout.orange : Color.white)
        return VStack(spacing: 7 * layout.y) {
            ComponentIcon(kind: kind, active: reading.active, side: side * min(layout.x, 1.06 * layout.y))
                .foregroundStyle(tint)
                .frame(height: 80 * layout.y)
            Text(title).tracking(0.42 * layout.x).font(.system(size: 31 * layout.x))
                .lineLimit(1).minimumScaleFactor(0.65)
        }.shadow(color: Color.black.opacity(0.4), radius: layout.x * 2, y: layout.y)
            .padding(.horizontal, 5 * layout.x).padding(.bottom, 4 * layout.y)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background { DashboardGlass(layout: layout) }
            .opacity(reading == .noData ? 0.61 : 1)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(reading.label).accessibilityIdentifier("component-" + id)
    }
}
