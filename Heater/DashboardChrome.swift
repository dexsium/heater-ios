import SwiftUI

// The reference is 899 pixels wide. The system owns both safe areas.
struct DashboardLayout {
    let x, y, header, action, bottom, controls: CGFloat
    static let slate = Color(red: 0.084, green: 0.143, blue: 0.178)
    static let orange = Color(red: 1, green: 0.545, blue: 0.01)
    static let mint = Color(red: 0.42, green: 0.90, blue: 0.59)
    static let hint = Color(red: 0.72, green: 0.78, blue: 0.82)
    static let edge = Color(red: 0.19, green: 0.32, blue: 0.48)
    static let rule = Color(red: 0.35, green: 0.51, blue: 0.66).opacity(0.9)
    static let blue = LinearGradient(colors: [Color(red: 0.16, green: 0.53, blue: 1),
                                            Color(red: 0.08, green: 0.38, blue: 0.87)],
                                     startPoint: .top, endPoint: .bottom)
    var inset: CGFloat { 25 * x }
    var radius: CGFloat { 31 * x }
    var fuelHeight: CGFloat { max(44, 110 * x) }
    var fuelGap: CGFloat { 26 * x }
    static let recordingHeight: CGFloat = 28
    init(size: CGSize, recording: Bool = false, fuelLines: Int = 0) {
        let scale = min(0.64, max(0.35, size.width / 899))
        x = scale
        header = max(44, 90 * scale)
        action = max(49, 119 * scale)
        bottom = max(12, 44 * scale)
        controls = max(116, 278 * scale)
        // Status 73 + sensors 510 + heading 114 + icons 242 + footer 119 + CTA gap 24.
        let fuelSpace = max(44, 110 * scale) + 26 * scale + CGFloat(fuelLines) * max(18, 42 * scale)
        let free = size.height - header - action - bottom - controls - fuelSpace - 2 - (recording ? Self.recordingHeight : 0)
        let fit = min(free / 1082, (free - 44) / 963)
        y = max(max(0.32, scale * 0.79), min(scale * 1.15, fit))
    }
}

struct DashboardBackdrop: View {
    static let top = Color(red: 0.055, green: 0.104, blue: 0.175)
    static let bottom = Color(red: 0.018, green: 0.048, blue: 0.09)

    var body: some View {
        LinearGradient(colors: [Self.top,
            Color(red: 0.022, green: 0.059, blue: 0.105), Color(red: 0.036, green: 0.092, blue: 0.153),
            Self.bottom], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    func heaterPageBackground() -> some View {
        self.scrollContentBackground(.hidden)
            // Size the page before drawing the gradient. A loading label or
            // an empty ScrollView can otherwise shrink it during navigation.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background { DashboardBackdrop().ignoresSafeArea() }
            #if os(iOS)
            .toolbarBackground(DashboardBackdrop.top, for: .navigationBar)
            #endif
    }
}

struct DashboardGlass: View {
    let layout: DashboardLayout
    var inset = false
    var groupedRow = false
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let radius = inset ? 25 * layout.x : layout.radius
        let shape = RoundedRectangle(cornerRadius: groupedRow ? 0 : radius, style: .continuous)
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

// Use the same glass as V1 recordings. Only the background measures itself,
// so a large accessibility font can still determine the height of a card.
struct HeaterCardSurface: View {
    var groupedRow = false

    var body: some View {
        GeometryReader { proxy in
            DashboardGlass(layout: DashboardLayout(size: proxy.size), groupedRow: groupedRow)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if os(iOS)
// Inset groups clip the outer corners. Keep the rows square inside each group
// so the backdrop never peeks through between two neighbouring controls.
private extension View {
    func heaterGroupedRows() -> some View {
        listRowBackground(HeaterCardSurface(groupedRow: true))
            .listRowSeparatorTint(DashboardLayout.rule.opacity(0.40))
    }
}

struct HeaterList<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        List { content.heaterGroupedRows() }
            .listStyle(.insetGrouped)
            .heaterPageBackground()
    }
}

struct HeaterForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Form { content.heaterGroupedRows() }
            .formStyle(.grouped)
            .heaterPageBackground()
    }
}
#endif

struct DashboardHeader: View {
    let layout: DashboardLayout
    var heaterNumber: Int? = nil
    let deviceName: String
    let back: () -> Void
    let settings: () -> Void
    var screens: (() -> Void)? = nil

    var body: some View {
        let u = layout.x
        ZStack {
            Text(heaterNumber.map { "Пульт отопителя №\($0)" } ?? "Пульт отопителя").tracking(1.18 * u)
                .font(.system(size: 43 * u, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.76).padding(.horizontal, (screens == nil ? 126 : 183) * u)
                .accessibilityLabel(heaterNumber.map { "Пульт отопителя №\($0), \(deviceName)" } ?? "Пульт отопителя, \(deviceName)")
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
            Text(state).tracking(0.42 * u).fontWeight(.regular).frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.64).padding(.trailing, 18 * u)
            Rectangle().fill(DashboardLayout.rule).frame(width: max(0.5, u), height: 45 * layout.y)
            Group {
                if let attach {
                    Button(action: attach) { module }.buttonStyle(.plain).accessibilityIdentifier("attachTestSensor")
                } else { module }
            }.frame(width: 371 * u, alignment: .trailing)
        }
        .font(.system(size: 34 * u, weight: .medium))
        .padding(.horizontal, 22 * u).padding(.bottom, 7 * layout.y)
        .frame(height: 73 * layout.y)
        .overlay(alignment: .bottom) { DashboardLayout.rule.frame(height: max(0.5, u)) }
    }
}

struct DashboardWeatherButton: View {
    let layout: DashboardLayout
    let diameter: CGFloat
    let weather: DashboardWeather
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var headline: String {
        if let temperature = weather.temperature {
            return temperature.replacingOccurrences(of: "-", with: "−")
        }
        if weather.loading { return "Обновление…" }
        return weather.place == nil ? "Выбрать город" : "Погода недоступна"
    }

    private var subtitle: String {
        weather.place.map { "На улице · " + $0 } ?? "На улице"
    }

    private var symbol: String {
        guard weather.temperature != nil else {
            return weather.place == nil ? "mappin.and.ellipse" : "exclamationmark.icloud"
        }
        return weather.symbol
    }

    private var spokenValue: String {
        var parts = [headline]
        if weather.temperature != nil {
            if !weather.condition.isEmpty { parts.append(weather.condition) }
            if weather.stale { parts.append("Данные устарели") }
            if weather.loading { parts.append("Обновление") }
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        let u = layout.x
        let scale: CGFloat = textSize.isAccessibilitySize ? 1.6 : (textSize >= .xxLarge ? 1.3 : 1)
        let compact = diameter < 170
        let width = min(486 * u, max(125, diameter * 0.765) * scale)
        let icon: CGFloat = compact ? 19 : 49 * u
        let shape = RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
        return Button(action: action) {
            HStack(spacing: compact ? 6 : 19 * u) {
                Group {
                    if weather.loading {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: symbol).resizable().scaledToFit()
                    }
                }.frame(width: icon, height: icon)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(verbatim: headline)
                            .font(.system(size: (weather.temperature == nil ? 12 : max(15, 32 * u)) * scale,
                                          weight: .bold))
                            .lineLimit(weather.temperature == nil ? 2 : 1)
                            .minimumScaleFactor(0.8).multilineTextAlignment(.leading)
                        if weather.stale && weather.temperature != nil {
                            Image(systemName: "clock").font(.caption).foregroundStyle(DashboardLayout.orange)
                        }
                    }
                    Text(verbatim: subtitle)
                        .font(.system(size: max(10, 21 * u) * scale))
                        .minimumScaleFactor(0.93)
                        .truncationMode(.tail)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, compact ? 7 : 19 * u).padding(.vertical, 4)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 78 * u)
            .background { DashboardGlass(layout: layout) }
            .overlay { shape.strokeBorder(DashboardLayout.edge, lineWidth: 0.6) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: subtitle))
        .accessibilityValue(Text(verbatim: spokenValue))
        .accessibilityHint("Открыть погоду и выбрать город")
        .accessibilityIdentifier("dashboardWeather")
        .contextMenu {
            if weather.temperature != nil, let url = URL(string: "https://open-meteo.com/") {
                Link("Источник погоды — Open-Meteo", destination: url)
            }
        }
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
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 66 * u)
                .foregroundStyle(warning == nil ? Color.white : DashboardLayout.orange)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text((warning?.rawValue ?? "Напряжение") + ", " + voltage))
            Rectangle().fill(DashboardLayout.rule).frame(width: max(0.5, u), height: 46 * layout.y)
            Button(action: openFaultGuide) {
                HStack(spacing: 18 * u) {
                    Image(systemName: fault.symbol).font(.system(size: 49 * u))
                    Text(fault.buttonTitle).font(.system(size: 35 * u)).minimumScaleFactor(0.72)
                }
                .foregroundStyle(fault == .clear ? Color.white : fault.tint)
                .padding(.horizontal, 16 * u)
                .frame(width: 431 * u, height: max(44, 119 * layout.y))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(fault.buttonTitle))
            .accessibilityValue(Text(fault.current?.title ?? ""))
            .accessibilityHint("Открыть список ошибок и рекомендации")
            .accessibilityIdentifier("heaterFaultButton")
        }.lineLimit(1).minimumScaleFactor(0.7)
            .overlay(alignment: .top) { DashboardLayout.rule.frame(height: max(0.5, u)) }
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

struct DashboardPowerBackground: View {
    let layout: DashboardLayout
    let stop: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: layout.radius)
        if stop { shape.fill(Color(red: 0.85, green: 0.19, blue: 0.12)) }
        else {
            shape.fill(DashboardLayout.blue).overlay {
                shape.strokeBorder(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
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
            .background { DashboardPowerBackground(layout: layout, stop: stop) }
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

    private var selection: Bool? { standby ? true : automatic }
    private var capsule: some View {
        Capsule().fill(Color(red: 0.13, green: 0.23, blue: 0.35).opacity(0.42))
            .overlay(Capsule().strokeBorder(DashboardLayout.edge.opacity(0.65), lineWidth: 0.6))
    }
    private var row: CGFloat { max(44, 87 * layout.x) }
    var body: some View {
        let u = layout.x
        VStack(spacing: 17 * u) {
            HStack(spacing: 0) {
                option("По температуре", auto: true)
                option("По мощности", auto: false)
            }
            .frame(height: row)
            .background { capsule.frame(height: 74 * u) }
            HStack(spacing: 40 * u) {
                step(-1)
                Text(value).font(.system(size: 65 * u, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, minHeight: 123 * u)
                    .background { capsule }.accessibilityIdentifier("settingValue")
                step(1)
            }.padding(.horizontal, 48 * u)
        }.padding(.horizontal, 23 * u)
            .frame(height: layout.controls)
            .background {
                let shape = RoundedRectangle(cornerRadius: 35 * u)
                shape.fill(LinearGradient(colors: [Color(red: 0.065, green: 0.136, blue: 0.22),
                                                    Color(red: 0.036, green: 0.096, blue: 0.16)],
                                          startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(LinearGradient(colors: [DashboardLayout.edge, DashboardLayout.edge.opacity(0.26)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.65)
            }.buttonStyle(SettingButtonStyle())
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
                .font(.system(size: 31 * layout.x, weight: selected ? .semibold : .regular))
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if selected {
                        Capsule().fill(DashboardLayout.blue)
                            .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.6), lineWidth: 0.6))
                            .frame(height: 74 * layout.x)
                    }
                }.contentShape(Rectangle())
        }.disabled(!enabled).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func step(_ direction: Int) -> some View {
        let available = enabled && (direction < 0 ? decrease : increase)
        let side = max(44, layout.x * 109)
        return Button { if available { change(direction) } } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(.system(size: 44 * layout.x, weight: .medium))
                .frame(width: side, height: side)
                .background {
                    Circle().fill(Color.blue.opacity(0.055))
                    Circle().strokeBorder(LinearGradient(colors: [DashboardLayout.rule, DashboardLayout.edge, .blue],
                                              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3 * layout.x)
                }.contentShape(Circle())
        }
        .disabled(!available)
        .opacity(available || !enabled ? 1 : 0.36)
        .accessibilityLabel(direction < 0 ? "Уменьшить" : "Увеличить")
    }
}
