import SwiftUI

/// Interpolate in sRGB. The whole fill has one colour at any point in time.
struct FuelTint: Equatable {
    let red, green, blue: Double

    static func at(_ level: Double) -> Self {
        let p = min(1, max(0, level))
        let empty = Self(red: 240, green: 68, blue: 68)
        let low = Self(red: 255, green: 138, blue: 61)
        let half = Self(red: 255, green: 190, blue: 88)
        let full = Self(red: 82, green: 212, blue: 154)
        if p <= 0.10 { return empty }
        if p < 0.25 { return empty.mix(low, (p - 0.10) / 0.15) }
        if p < 0.50 { return low.mix(half, (p - 0.25) / 0.25) }
        return half.mix(full, (p - 0.50) / 0.50)
    }

    private func mix(_ other: Self, _ weight: Double) -> Self {
        Self(red: red + (other.red - red) * weight,
             green: green + (other.green - green) * weight,
             blue: blue + (other.blue - blue) * weight)
    }

    var color: Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255)
    }
}

private struct FuelLevelBar: View, Animatable {
    var level: Double
    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(red: 0.15, green: 0.25, blue: 0.37))
                if level > 0 {
                    Capsule().fill(FuelTint.at(level).color)
                        .frame(width: proxy.size.width * CGFloat(min(1, level)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct DashboardFuelCard: View {
    let layout: DashboardLayout
    let fuel: DashboardFuel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    private var scale: CGFloat { max(0.38, layout.x * textScale) }
    private var amber: Color { FuelTint.at(0.5).color }
    private var red: Color { FuelTint.at(0).color }

    var body: some View {
        let u = layout.x
        let outline = RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    amount.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    amount
                }
            }
            if let warning = fuel.warning, fuel.remaining != nil {
                Text(warning)
                    .font(.system(size: 29 * scale, weight: .semibold))
                    .foregroundStyle(fuel.remaining == 0 ? red : amber)
                    .padding(.top, 6 * u)
            }
            if let detail = fuel.lastKnownText ?? fuel.runtime {
                Label {
                    Text(verbatim: detail)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: fuel.lastKnown == nil ? "clock" : "clock.arrow.circlepath")
                }
                .font(.system(size: max(12, 28 * scale)))
                .foregroundStyle(fuel.lastKnown == nil ? DashboardLayout.hint : amber)
                .padding(.top, 6 * u)
            }
            if let level = fuel.fraction {
                FuelLevelBar(level: level)
                    .frame(height: max(4, 10 * u))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: level)
                    .padding(.top, 19 * u)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 37 * u).padding(.trailing, 34 * u)
        .padding(.top, 14 * u).padding(.bottom, 17 * u)
        .frame(maxWidth: .infinity, minHeight: layout.fuelHeight, alignment: .leading)
        .background {
            outline.fill(LinearGradient(colors: [Color(red: 0.051, green: 0.112, blue: 0.18),
                                                  Color(red: 0.03, green: 0.078, blue: 0.135)],
                                        startPoint: .top, endPoint: .bottom))
            outline.strokeBorder(LinearGradient(colors: [DashboardLayout.rule.opacity(0.85),
                                                         DashboardLayout.edge.opacity(0.78)],
                                                startPoint: .top, endPoint: .bottom), lineWidth: 0.65)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Топливо")
        .accessibilityValue(Text(verbatim: fuel.voiceOverValue))
        .accessibilityIdentifier("dashboardFuel")
    }

    private var title: some View {
        HStack(spacing: 27 * layout.x) {
            Image(systemName: "fuelpump")
                .font(.system(size: 40 * layout.x, weight: .medium))
                .frame(width: 46 * layout.x, height: 46 * layout.x)
                .foregroundStyle(amber).accessibilityHidden(true)
            Text("Топливо")
                .font(.system(size: 33 * scale))
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder private var amount: some View {
        if let liters = fuel.remaining {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12 * layout.x) {
                    remaining(liters)
                    milliliters(liters)
                    capacity
                }.fixedSize()
                VStack(alignment: .leading, spacing: 2) {
                    remaining(liters)
                    milliliters(liters)
                    capacity
                }
            }
        } else {
            VStack(alignment: .trailing, spacing: 2) {
                Text(fuel.warning ?? "Нет данных")
                    .font(.system(size: 31 * scale, weight: .medium))
                    .foregroundStyle(fuel.warning == nil ? Color.white : amber)
                if let size = fuel.capacity {
                    Text("Бак " + DashboardFuel.liters(size))
                        .font(.system(size: 27 * scale).monospacedDigit())
                        .foregroundStyle(DashboardLayout.hint)
                }
            }
        }
    }

    private func remaining(_ value: Double) -> some View {
        Text(verbatim: (fuel.uncertain ? "≈ " : "") + DashboardFuel.liters(value))
            .font(.system(size: 37 * scale, weight: .semibold).monospacedDigit())
            .foregroundStyle(value == 0 ? red : Color.white)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    private func milliliters(_ value: Double) -> some View {
        Text(verbatim: "(" + DashboardFuel.milliliters(value) + ")")
            .font(.system(size: max(11, 25 * scale)).monospacedDigit())
            .foregroundStyle(DashboardLayout.hint)
    }

    @ViewBuilder private var capacity: some View {
        if let size = fuel.capacity {
            Text(verbatim: "из " + DashboardFuel.liters(size))
                .font(.system(size: 28 * scale).monospacedDigit())
                .foregroundStyle(Color(red: 0.64, green: 0.74, blue: 0.84))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

#if DEBUG && os(iOS)
#Preview("Топливо") {
    DashboardFuelCard(layout: DashboardLayout(size: CGSize(width: 393, height: 759)), fuel: .demo)
        .padding(11).background(DashboardBackdrop())
}
#endif
