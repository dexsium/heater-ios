import SwiftUI

// The supplied portrait has an 887-point design grid. The system owns the
// status area and home indicator. Scale only the content between them.
struct DashboardLayout {
    let x: CGFloat
    let y: CGFloat
    let header: CGFloat
    let action: CGFloat
    let bottom: CGFloat
    let controls: CGFloat
    static let slate = Color(red: 0.084, green: 0.143, blue: 0.178)
    static let orange = Color(red: 1, green: 0.545, blue: 0.01)
    static let mint = Color(red: 0.21, green: 0.90, blue: 0.45)
    static let hint = Color(red: 0.72, green: 0.78, blue: 0.82)
    var inset: CGFloat { 20 * x }
    var radius: CGFloat { 32 * x }
    init(size: CGSize) {
        let scale = min(0.64, max(0.35, size.width / 887))
        x = scale
        header = max(44, 96 * scale)
        action = max(49, 111 * scale)
        bottom = max(9, 40 * scale)
        controls = max(104, 222 * scale)
        let available = size.height - header - action - bottom - controls
        // The status, cards, indicators, footer and gaps occupy 1127 units.
        // The two control rows keep their touch targets on short screens.
        let fit = min((available - 2) / 1127, (available - 2 - 44) / (1127 - 92))
        y = max(max(0.36, scale * 0.84), min(scale * 1.14, fit))
    }
}

/// The diagonal highlight is shared across the whole screen, including the
/// safe areas. Nothing behind it depends on the status refresh or the animations.
struct DashboardBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.012, green: 0.040, blue: 0.066)
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: Color(red: 0.019, green: 0.067, blue: 0.105), location: 0.20),
                .init(color: Color(red: 0.035, green: 0.105, blue: 0.154), location: 0.39),
                .init(color: Color(red: 0.066, green: 0.162, blue: 0.226), location: 0.455),
                .init(color: Color(red: 0.041, green: 0.113, blue: 0.163), location: 0.523),
                .init(color: Color(red: 0.019, green: 0.063, blue: 0.100), location: 0.68),
                .init(color: .clear, location: 1)
            ], startPoint: .topLeading, endPoint: UnitPoint(x: 1.60, y: 0.40))
            LinearGradient(stops: [
                .init(color: Color.black.opacity(0.15), location: 0),
                .init(color: .clear, location: 0.18),
                .init(color: .clear, location: 0.62),
                .init(color: Color(red: 0.007, green: 0.030, blue: 0.055).opacity(0.85), location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DashboardGlass: View {
    let layout: DashboardLayout
    var inset = false
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: inset ? 25 * layout.x : layout.radius, style: .continuous)
        let tint = Color(red: 0.76, green: 0.90, blue: 0.96)
        ZStack {
            if opaque {
                shape.fill(inset ? Color(red: 0.14, green: 0.21, blue: 0.25) : DashboardLayout.slate)
            } else {
                shape.fill(LinearGradient(stops: [
                    .init(color: tint.opacity(0.113), location: 0),
                    .init(color: tint.opacity(0.066), location: 0.32),
                    .init(color: tint.opacity(0.071), location: 0.60),
                    .init(color: tint.opacity(0.110), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                shape.fill(LinearGradient(stops: [
                    .init(color: Color.white.opacity(0.054), location: 0),
                    .init(color: .clear, location: 0.07),
                    .init(color: .clear, location: 0.92),
                    .init(color: Color.white.opacity(0.032), location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .opacity(inset ? 0.5 : 1)
            }
        }.opacity(inset && !opaque ? 0.6 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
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
            Text("Пульт отопителя").tracking(1.18 * u)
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
            Text(local ? "По Wi-Fi" : (online ? "Модуль в сети" : "Нет связи")).tracking(0.65 * layout.x)
                .lineLimit(1).minimumScaleFactor(0.70)
        }.foregroundStyle(online ? DashboardLayout.mint : Color.red)
    }

    var body: some View {
        let u = layout.x
        HStack(spacing: 0) {
            Text(state).tracking(0.72 * u).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.64).padding(.trailing, 18 * u)
            Rectangle().fill(Color.white.opacity(0.92)).frame(width: max(0.5, u), height: 45 * layout.y)
            Group {
                if let attach {
                    Button(action: attach) { module }.buttonStyle(.plain).accessibilityIdentifier("attachTestSensor")
                } else { module }
            }.frame(width: 350 * u, alignment: .trailing)
        }
        .font(.system(size: 34 * u, weight: .medium))
        .padding(.horizontal, 30 * u).padding(.bottom, 7 * layout.y)
        .frame(height: 91 * layout.y)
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
            VStack(alignment: .leading, spacing: 3 * layout.y) {
                Text("Температура теплообменника").tracking(0.67 * u)
                    .font(.system(size: 35 * u, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                Text(hasData ? value : "Нет данных")
                    .font(.system(size: 31 * u, weight: hasData ? .semibold : .regular))
                    .foregroundStyle(hasData ? Color.white : DashboardLayout.hint)
                    .accessibilityIdentifier("heatExchangerValue")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.leading, 45 * u).padding(.trailing, 20 * u)
            .frame(height: 107 * layout.y)
            .background { DashboardGlass(layout: layout) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Температура теплообменника")
            .accessibilityValue(hasData ? value : "Нет данных")
            .accessibilityIdentifier("heatExchangerCard")
    }
}

extension HeaterFaultState {
    var symbol: String {
        switch self {
        case .clear: return "checkmark.circle"
        case .fault: return "exclamationmark.triangle"
        case .unknown, .unavailable: return "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .clear: return DashboardLayout.mint
        case .fault: return Color(red: 1, green: 0.44, blue: 0.41)
        case .unknown: return DashboardLayout.orange
        case .unavailable: return DashboardLayout.hint
        }
    }
}

struct DashboardFooter: View {
    let layout: DashboardLayout
    let voltage: String
    let warning: SupplyWarning?
    let fault: HeaterFaultState
    let openFaultGuide: () -> Void
    var body: some View {
        let u = layout.x
        HStack(spacing: 0) {
            HStack(spacing: 36 * u) {
                BatteryMark().frame(width: 63 * u, height: 41 * u)
                Text(voltage).font(.system(size: 46 * u, weight: .bold))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 52 * u)
                .foregroundStyle(warning == nil ? Color.white : DashboardLayout.orange)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text((warning?.rawValue ?? "Напряжение") + ", " + voltage))
            Rectangle().fill(Color.white.opacity(0.75)).frame(width: max(0.5, u), height: 46 * layout.y)
            Button(action: openFaultGuide) {
                HStack(spacing: 18 * u) {
                    Image(systemName: fault.symbol).font(.system(size: 49 * u))
                    Text(fault.buttonTitle).font(.system(size: 35 * u)).minimumScaleFactor(0.72)
                    Image(systemName: "chevron.right").font(.system(size: 21 * u, weight: .semibold))
                        .foregroundStyle(DashboardLayout.hint)
                }
                .foregroundStyle(fault == .clear ? Color.white : fault.tint)
                .padding(.horizontal, 16 * u)
                .frame(width: 431 * u, height: max(44, 92 * layout.y))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(fault.buttonTitle))
            .accessibilityValue(Text(fault.current?.title ?? ""))
            .accessibilityHint("Открыть список ошибок и рекомендации")
            .accessibilityIdentifier("heaterFaultButton")
        }.lineLimit(1).minimumScaleFactor(0.7)
            .background { DashboardGlass(layout: layout) }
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
            .font(.system(size: 46 * layout.x, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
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
    let standby: Bool
    let value: String
    let enabled: Bool
    let decrease: Bool
    let increase: Bool
    let choose: (Bool) -> Void
    let change: (Int) -> Void

    // Use the same neutral selection in standby as in the design. A missing
    // setting still has no numeric value and cannot trigger a command.
    private var selection: Bool? { standby ? true : automatic }
    private var track: RoundedRectangle {
        RoundedRectangle(cornerRadius: 25 * layout.x, style: .continuous)
    }

    var body: some View {
        let u = layout.x
        let v = layout.y
        let height = layout.controls - 13 * v
        let rowHeight = max(44, (height - 18 * v) / 2)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                option("По температуре", auto: true)
                option("По мощности", auto: false)
            }
            .frame(height: rowHeight)
            .background { DashboardGlass(layout: layout, inset: true).frame(height: min(rowHeight, 72 * v)) }
            HStack(spacing: 0) {
                step(-1)
                Text(value).font(.system(size: automatic == nil ? 49 * u : 52 * u, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("settingValue")
                step(1)
            }.frame(height: rowHeight)
        }.padding(.horizontal, 23 * u)
            .frame(height: height)
            .background { DashboardGlass(layout: layout) }
            .padding(.top, 13 * v)
            .buttonStyle(SettingButtonStyle())
    }

    private struct SettingButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.66 : 1)
        }
    }

    private func option(_ title: String, auto: Bool) -> some View {
        let selected = selection == auto
        return Button { if enabled && auto != automatic { choose(auto) } } label: {
            Text(title)
                .font(.system(size: 32 * layout.x, weight: selected ? .bold : .medium))
                .foregroundStyle(selected ? Color.white : DashboardLayout.hint)
                .lineLimit(1).minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if selected {
                        track.fill(LinearGradient(colors: [
                            Color.white.opacity(enabled ? 0.28 : 0.21),
                            Color.white.opacity(enabled ? 0.19 : 0.14),
                            Color.white.opacity(enabled ? 0.25 : 0.20)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(height: 72 * layout.y)
                    }
                }
                .contentShape(Rectangle())
        }.disabled(!enabled).accessibilityAddTraits(automatic == auto ? .isSelected : [])
    }

    private func step(_ direction: Int) -> some View {
        let available = enabled && (direction < 0 ? decrease : increase)
        return Button { if available { change(direction) } } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(.system(size: 34 * layout.x, weight: .bold))
                .frame(width: layout.x * 182).frame(maxHeight: .infinity)
                .background {
                    DashboardGlass(layout: layout, inset: true)
                        .frame(height: 77 * layout.y)
                }
                .contentShape(Rectangle())
        }
        .disabled(!available)
        .opacity(available ? 1 : (enabled ? 0.36 : 0.88))
        .accessibilityLabel(direction < 0 ? "Уменьшить" : "Увеличить")
    }
}
