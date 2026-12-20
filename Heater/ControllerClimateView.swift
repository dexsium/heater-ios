import SwiftUI

struct DashboardClimateView: View {
    let layout: DashboardLayout
    let climate: DashboardClimate
    let exchanger: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    let openHistory: (() -> Void)?
    var weather: DashboardWeather? = nil
    var onWeather: () -> Void = {}

    var body: some View {
        let u = layout.x
        let v = layout.y
        let scale = min(u, 1.07 * v)
        let height = 510 * v
        // Use spare room above and below the dial first. On shorter displays
        // keep both buttons separate and reserve the full 44 pt weather target.
        let gap = weather == nil ? 0 : max(3, (height - 382 * scale - 44) / 6)
        let minimum: CGFloat = textSize >= .xxLarge ? 146 : 120
        let diameter = weather == nil ? 382 * scale : max(minimum, min(382 * scale, height - 44 - 6 * gap))
        let dialScale = diameter / 382
        let lift = weather == nil ? 34 * v : min(34 * v, max(0, (382 * dialScale - 314 * scale) / 2))
        // The first column sets a single horizontal centre for both buttons.
        Grid(alignment: .center, horizontalSpacing: 12 * u, verticalSpacing: gap) {
            if let weather {
                GridRow {
                    DashboardWeatherButton(layout: layout, diameter: diameter,
                                           weather: weather, action: onWeather)
                    if weather.temperature != nil, let source = URL(string: "https://open-meteo.com/") {
                        Link(destination: source) {
                            HStack(spacing: 3) {
                                Text("Open-Meteo")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(DashboardLayout.hint)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 48 * u)
                        .accessibilityLabel("Источник погоды Open-Meteo")
                        .accessibilityIdentifier("dashboardWeatherSource")
                    }
                }
            }
            GridRow {
                Button { openHistory?() } label: {
                    sensor(dialScale).contentShape(Circle())
                }.buttonStyle(.plain).disabled(openHistory == nil)
                    .accessibilityLabel("Наш пульт. История измерений")
                    .accessibilityValue(Text(climate.controller == nil ? "Нет данных" :
                        climate.controllerTemperature + ", " + climate.controllerHumidity))
                    .accessibilityIdentifier("openMeasurementHistory")
                    .frame(width: 512 * u)
                readings(scale: scale).offset(y: -lift)
            }
        }
        // Let larger text use the remaining bottom margin before growing the
        // scrollable content. The weather-free demo retains its centred dial.
        .padding(.top, gap).padding(.bottom, weather == nil ? 0 : 10)
        .frame(minHeight: height, alignment: weather == nil ? .center : .top)
    }

    private func readings(scale: CGFloat) -> some View {
        let u = layout.x
        let v = layout.y
        return HStack(spacing: 0) {
            Rectangle().fill(DashboardLayout.rule).frame(width: max(0.5, u), height: 321 * v)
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
        }
    }

    private func sensor(_ s: CGFloat) -> some View {
        let blend = DialColors(climate.controller?.temperature)
        let frost = climate.showsFrost
        let color = blend.rim
        let core = blend.core
        let edge = blend.edge
        let humidity = climate.controllerHumidity.replacingOccurrences(of: ",0 %", with: "%")
            .replacingOccurrences(of: " %", with: "%")
        return VStack(spacing: 0) {
            Text(verbatim: climate.controllerTemperature.replacingOccurrences(of: "-", with: "−"))
                .font(.system(size: (frost ? 69 : 80) * s, weight: .bold)).tracking(-1 * s)
                .offset(y: frost ? 7 * s : 0)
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
            if frost {
                DialFrost().clipShape(Circle()).allowsHitTesting(false).accessibilityHidden(true)
                Circle().strokeBorder(Color.cyan.opacity(0.72), lineWidth: 6 * s).blur(radius: 7 * s)
            }
            Circle().strokeBorder(LinearGradient(colors: [frost ? .white : color, color],
                                                startPoint: .top, endPoint: .bottom), lineWidth: 3.2 * s)
                .shadow(color: color.opacity(frost ? 0.94 : 0.48), radius: 11 * s)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: blend)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: frost)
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

/// Fixed geometry so a telemetry refresh never rearranges the ice.
private struct DialFrost: View {
    private static let crystals: [Path] = {
        var paths = [Path(), Path(), Path()]
        func noise(_ index: Int) -> CGFloat {
            let value = sin(Double(index) * 137.17 + 42) * 43758.5453
            return CGFloat(value - floor(value))
        }
        func branch(_ p: CGPoint, _ angle: CGFloat, _ length: CGFloat, _ depth: Int) {
            let dx = cos(angle) * length, dy = sin(angle) * length
            paths[depth].move(to: p)
            paths[depth].addLine(to: CGPoint(x: p.x + dx, y: p.y + dy))
            guard depth > 0 else { return }
            for i in 1...3 {
                let t = CGFloat(i) * 0.24
                let base = CGPoint(x: p.x + dx * t, y: p.y + dy * t)
                let size = length * (0.4 - t * 0.24)
                branch(base, angle - 0.84, size, depth - 1)
                branch(base, angle + 0.84, size, depth - 1)
            }
        }
        for i in 0..<560 {
            let a = CGFloat(i) * 3.44 / 560 - 1.72
            let strength = max(0, 1 - abs(a) / 1.72)
            let radius = 190 - 9 * noise(i) * strength
            let start = CGPoint(x: 191 + radius * sin(a), y: 191 - radius * cos(a))
            let length = 3 + (i % 9 == 0 ? 30.0 : 14.0) * noise(i + 23) * sqrt(strength)
            branch(start, .pi / 2 + a + (noise(i + 45) - 0.5) * 1.3, length, i % 3 == 0 ? 2 : 1)
        }
        return paths
    }()

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 382, y: size.height / 382)
            let sky = Color(red: 0.50, green: 0.80, blue: 1)
            let shine = Gradient(colors: [.white.opacity(0.85), sky.opacity(0.74), sky.opacity(0)])
            let frost = GraphicsContext.Shading.linearGradient(shine, startPoint: .zero, endPoint: CGPoint(x: 0, y: 224))
            for (i, path) in Self.crystals.enumerated() {
                context.stroke(path, with: frost, lineWidth: CGFloat(i + 1) * 0.27)
            }
            for (x, y, length, width) in [(144.0, 10.0, 56.0, 10.0), (188, 5, 72, 12), (235, 10, 53, 10)] {
                var ice = context
                ice.translateBy(x: x, y: y)
                ice.scaleBy(x: width, y: length)
                var taper = Path()
                taper.move(to: CGPoint(x: -1, y: 0))
                taper.addCurve(to: CGPoint(x: -0.22, y: 0.89), control1: CGPoint(x: -0.37, y: 0.24),
                               control2: CGPoint(x: -0.48, y: 0.54))
                taper.addQuadCurve(to: CGPoint(x: 0.14, y: 0.93), control: CGPoint(x: 0.02, y: 1.09))
                taper.addCurve(to: CGPoint(x: 1, y: 0), control1: CGPoint(x: 0.56, y: 0.52),
                               control2: CGPoint(x: 0.29, y: 0.29))
                taper.closeSubpath()
                let refraction = Gradient(colors: [.white, sky.opacity(0.92), sky.opacity(0.28),
                                                    .white.opacity(0.74), sky.opacity(0.4), .white])
                ice.fill(taper, with: .linearGradient(refraction, startPoint: CGPoint(x: -0.68, y: 0),
                                                       endPoint: CGPoint(x: 0.68, y: 0.02)))
                context.stroke(taper.applying(CGAffineTransform(translationX: x, y: y).scaledBy(x: width, y: length)),
                               with: .color(.white.opacity(0.8)), lineWidth: 0.8)
            }
        }
    }
}
