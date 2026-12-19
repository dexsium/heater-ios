import SwiftUI

// The supplied portrait has a 887-point design grid. The system owns the
// status area and home indicator. Scale only the content between them.
struct DashboardLayout {
    let x: CGFloat
    let y: CGFloat
    let header: CGFloat
    let action: CGFloat
    let bottom: CGFloat
    let controls: CGFloat
    static let graphite = Color(red: 0.149, green: 0.149, blue: 0.157)
    static let orange = Color(red: 1, green: 0.438, blue: 0)
    static let mint = Color(red: 0.39, green: 0.97, blue: 0.48)
    static let hint = Color(white: 0.78)
    var inset: CGFloat { 18 * x }
    var radius: CGFloat { 25 * x }
    init(size: CGSize) {
        let scale = min(0.64, max(0.35, size.width / 887))
        x = scale
        header = max(44, 98 * scale)
        action = max(49, 113 * scale)
        bottom = max(9, 32 * scale)
        controls = max(116, 235 * scale)
        let available = size.height - header - action - bottom - controls
        y = max(max(0.30, scale * 0.707), min(scale * 1.14, (available - 2) / 1379))
    }
}

struct DashboardHeader: View {
    let layout: DashboardLayout
    let deviceName: String
    let back: () -> Void
    let settings: () -> Void
    var screens: (() -> Void)? = nil

    var body: some View {
        let u = layout.x
        ZStack {
            Text("Пульт отопителя").tracking(0.85 * u)
                .font(.system(size: 43 * u, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.76).padding(.horizontal, (screens == nil ? 126 : 183) * u)
                .accessibilityLabel("Пульт отопителя, \(deviceName)")
            HStack(spacing: 0) {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.system(size: 39 * u, weight: .medium))
                        .frame(width: max(44, 90 * u), height: layout.header).contentShape(Rectangle())
                }.accessibilityLabel("Назад")
                Spacer(minLength: 0)
                if let screens {
                    Button(action: screens) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 30 * u))
                            .frame(width: 44, height: layout.header).contentShape(Rectangle())
                    }.accessibilityLabel("Все экраны демо")
                }
                Button(action: settings) {
                    Image(systemName: "gearshape").font(.system(size: 49 * u, weight: .regular))
                        .frame(width: max(44, 90 * u), height: layout.header).contentShape(Rectangle())
                }.accessibilityLabel("Настройки")
            }.padding(.horizontal, 17 * u)
        }.frame(height: layout.header).foregroundStyle(.white).buttonStyle(.plain)
    }
}

struct DashboardStatusLine: View {
    let layout: DashboardLayout
    let state: String
    let online: Bool
    let local: Bool
    var attach: (() -> Void)? = nil

    private var module: some View {
        HStack(spacing: 19 * layout.x) {
            Circle().frame(width: 23 * layout.x, height: 23 * layout.x)
            Text(local ? "По Wi-Fi" : (online ? "Модуль в сети" : "Нет связи"))
                .lineLimit(1).minimumScaleFactor(0.70)
        }.foregroundStyle(online ? DashboardLayout.mint : Color.red)
    }

    var body: some View {
        let u = layout.x
        HStack(spacing: 0) {
            Text(state).tracking(0.75 * u).frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.64).padding(.trailing, 18 * u)
            Rectangle().fill(Color.white.opacity(0.67)).frame(width: max(0.5, u), height: 48 * layout.y)
            Group {
                if let attach {
                    Button(action: attach) { module }.buttonStyle(.plain).accessibilityIdentifier("attachTestSensor")
                } else { module }
            }.frame(width: 354 * u, alignment: .trailing)
        }
        .font(.system(size: 35 * u, weight: .regular))
        .padding(.horizontal, 30 * u).padding(.bottom, 14 * layout.y)
        .frame(height: 105 * layout.y)
    }
}

struct HeatExchangerCard: View {
    let layout: DashboardLayout
    let value: String
    let hasData: Bool

    var body: some View {
        let u = layout.x
        HStack(spacing: 36 * u) {
            Path { p in
                for i in 0..<3 {
                    let x = CGFloat(18 + i * 20)
                    p.move(to: CGPoint(x: x, y: 43))
                    p.addCurve(to: CGPoint(x: x + 2, y: 4), control1: CGPoint(x: x + 13, y: 28),
                               control2: CGPoint(x: x - 12, y: 23))
                }
                p.move(to: CGPoint(x: 4, y: 58))
                p.addLine(to: CGPoint(x: 75, y: 58))
            }.stroke(style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .frame(width: 79, height: 62).scaleEffect(u).frame(width: 79 * u, height: 62 * u)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6 * layout.y) {
                Text("Температура теплообменника")
                    .font(.system(size: 35 * u, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                Text(hasData ? value : "Нет данных")
                    .font(.system(size: 31 * u, weight: hasData ? .semibold : .regular))
                    .foregroundStyle(hasData ? Color.white : DashboardLayout.hint)
                    .accessibilityIdentifier("heatExchangerValue")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.leading, 45 * u).padding(.trailing, 20 * u)
            .frame(height: 130 * layout.y)
            .background(DashboardLayout.graphite, in: RoundedRectangle(cornerRadius: layout.radius))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Температура теплообменника")
            .accessibilityValue(hasData ? value : "Нет данных")
            .accessibilityIdentifier("heatExchangerCard")
    }
}

struct DashboardFooter: View {
    let layout: DashboardLayout
    let voltage: String
    let error: String
    var body: some View {
        let u = layout.x
        let normal = error == "Нет ошибок"
        let unknown = error == "Нет данных"
        HStack(spacing: 0) {
            HStack(spacing: 36 * u) {
                BatteryMark().frame(width: 63 * u, height: 41 * u)
                Text(voltage).font(.system(size: 46 * u, weight: .bold))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 52 * u)
            Rectangle().fill(Color.white.opacity(0.75)).frame(width: max(0.5, u), height: 53 * layout.y)
            HStack(spacing: 26 * u) {
                Image(systemName: normal ? "checkmark.circle" : unknown ? "questionmark.circle" : "exclamationmark.triangle")
                    .font(.system(size: 49 * u, weight: .regular))
                Text(error).font(.system(size: 35 * u, weight: .regular)).lineLimit(2).minimumScaleFactor(0.64)
            }.foregroundStyle(normal ? .white : unknown ? DashboardLayout.hint : .red)
                .frame(width: 435 * u)
        }.lineLimit(1).minimumScaleFactor(0.7)
            .frame(height: 109 * layout.y)
            .background(DashboardLayout.graphite, in: RoundedRectangle(cornerRadius: layout.radius))
    }
}

private struct BatteryMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 64, y: size.height / 42)
            let body = Path(roundedRect: CGRect(x: 3, y: 8, width: 58, height: 30), cornerRadius: 3)
            context.stroke(body, with: .foreground, lineWidth: 6)
            for x in [CGFloat(16), 48] {
                context.fill(Path(CGRect(x: x - 6, y: 0, width: 12, height: 6)), with: .foreground)
                var p = Path()
                p.move(to: CGPoint(x: x - 4, y: 23))
                p.addLine(to: CGPoint(x: x + 4, y: 23))
                p.move(to: CGPoint(x: x, y: 19))
                p.addLine(to: CGPoint(x: x, y: 27))
                context.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
        }
    }
}

struct DashboardPowerStyle: ButtonStyle {
    let layout: DashboardLayout
    var stop = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 45 * layout.x, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, minHeight: layout.action)
            .foregroundStyle(.white)
            .background(stop ? Color(red: 0.85, green: 0.19, blue: 0.12) : DashboardLayout.orange,
                        in: RoundedRectangle(cornerRadius: layout.radius))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.48)
            .contentShape(Rectangle())
    }
}

struct DashboardAdjustment: View {
    let layout: DashboardLayout
    let automatic: Bool?
    let value: String
    let enabled: Bool
    let decrease: Bool
    let increase: Bool
    let choose: (Bool) -> Void
    let change: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                option("По температуре", auto: true)
                option("По мощности", auto: false)
            }.frame(height: max(44, 93 * layout.x)).padding(4)
            HStack(spacing: 4) {
                step(-1)
                Text(value).font(.system(size: 56 * layout.x, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(enabled ? Color.white : DashboardLayout.hint)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("settingValue")
                step(1)
            }.padding(.horizontal, 6).padding(.bottom, 6)
        }.frame(height: layout.controls - 19 * layout.y)
            .background(DashboardLayout.graphite, in: RoundedRectangle(cornerRadius: layout.radius))
            .padding(.top, 19 * layout.y)
            .buttonStyle(SettingButtonStyle())
    }

    private struct SettingButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
        }
    }

    private func option(_ title: String, auto: Bool) -> some View {
        Button { if enabled && auto != automatic { choose(auto) } } label: {
            Text(title).font(.system(size: 32 * layout.x, weight: .semibold)).lineLimit(1)
                .minimumScaleFactor(0.72).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(automatic == auto ? (enabled ? DashboardLayout.orange : Color.white.opacity(0.09)) : .clear,
                            in: RoundedRectangle(cornerRadius: 19 * layout.x)).contentShape(Rectangle())
        }.disabled(!enabled).opacity(enabled ? 1 : 0.60)
            .accessibilityAddTraits(automatic == auto ? .isSelected : [])
    }
    private func step(_ direction: Int) -> some View {
        let available = enabled && (direction < 0 ? decrease : increase)
        return Button { if available { change(direction) } } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(.system(size: 42 * layout.x, weight: .bold))
                .frame(width: layout.x * 196).frame(maxHeight: .infinity)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18 * layout.x))
                .contentShape(Rectangle())
        }.disabled(!available).opacity(available ? 1 : 0.62)
            .accessibilityLabel(direction < 0 ? "Уменьшить" : "Увеличить")
    }
}
