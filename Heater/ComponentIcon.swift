import SwiftUI

// Scalable, native drawings based on the supplied dashboard artwork.
struct ComponentIcon: View {
    enum Kind { case pump, fan, glowPlug, priming, purge }
    let kind: Kind
    var active = false
    var side: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if active && !reduceMotion && scenePhase == .active {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                drawing(phase: phase, animated: true)
            }
        } else {
            drawing(phase: 0, animated: false)
        }
    }

    private func drawing(phase: Double, animated: Bool) -> some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                switch kind {
                case .pump:
                    pump(size: size)
                        .offset(x: animated ? CGFloat(sin(phase * .pi * 2)) * size * 0.045 : 0)
                case .fan:
                    fan(size: size)
                        .rotationEffect(.degrees(animated ? phase * 360 : 0))
                case .glowPlug:
                    glowPlug(size: size)
                        .opacity(animated ? 0.65 + 0.35 * (0.5 + 0.5 * sin(phase * .pi * 2)) : 1)
                case .priming:
                    priming(size: size, phase: animated ? phase : 0, animated: animated)
                case .purge:
                    purge(size: size)
                        .rotationEffect(.degrees(animated ? phase * 360 : 0))
                }
            }.frame(width: geo.size.width, height: geo.size.height)
        }.frame(width: side, height: side).accessibilityHidden(true)
    }

    private func stroke(_ path: Path, size: CGFloat) -> some View {
        path.stroke(style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round, lineJoin: .round))
    }
    private func pump(size: CGFloat) -> some View {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: size * 0.28, y: size * 0.34, width: size * 0.44, height: size * 0.32),
                         cornerSize: CGSize(width: size * 0.03, height: size * 0.03))
        p.move(to: CGPoint(x: size * 0.28, y: size * 0.40)); p.addLine(to: CGPoint(x: size * 0.20, y: size * 0.40)); p.addLine(to: CGPoint(x: size * 0.20, y: size * 0.60)); p.addLine(to: CGPoint(x: size * 0.28, y: size * 0.60))
        p.move(to: CGPoint(x: size * 0.72, y: size * 0.40)); p.addLine(to: CGPoint(x: size * 0.80, y: size * 0.40)); p.addLine(to: CGPoint(x: size * 0.80, y: size * 0.60)); p.addLine(to: CGPoint(x: size * 0.72, y: size * 0.60))
        p.move(to: CGPoint(x: size * 0.04, y: size * 0.50)); p.addLine(to: CGPoint(x: size * 0.20, y: size * 0.50))
        p.move(to: CGPoint(x: size * 0.80, y: size * 0.50)); p.addLine(to: CGPoint(x: size * 0.96, y: size * 0.50))
        return stroke(p, size: size)
    }
    private func fan(size: CGFloat) -> some View {
        ZStack {
            ForEach(0..<3) { blade in
                Path { p in
                    p.move(to: CGPoint(x: size * 0.50, y: size * 0.48))
                    p.addCurve(to: CGPoint(x: size * 0.60, y: size * 0.06), control1: CGPoint(x: size * 0.25, y: size * 0.20), control2: CGPoint(x: size * 0.38, y: size * 0.01))
                    p.addCurve(to: CGPoint(x: size * 0.72, y: size * 0.18), control1: CGPoint(x: size * 0.65, y: size * 0.06), control2: CGPoint(x: size * 0.69, y: size * 0.11))
                    p.addCurve(to: CGPoint(x: size * 0.50, y: size * 0.48), control1: CGPoint(x: size * 0.58, y: size * 0.24), control2: CGPoint(x: size * 0.54, y: size * 0.35))
                    p.closeSubpath()
                }.rotationEffect(.degrees(Double(blade) * 120))
            }
            Circle().frame(width: size * 0.15, height: size * 0.15)
        }.frame(width: size, height: size)
    }
    private func glowPlug(size: CGFloat) -> some View {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: size * 0.22, y: size * 0.23, width: size * 0.28, height: size * 0.54), cornerSize: CGSize(width: size * 0.06, height: size * 0.06))
        for y in [CGFloat(0.39), CGFloat(0.58)] { p.move(to: CGPoint(x: size * 0.05, y: size * y)); p.addLine(to: CGPoint(x: size * 0.34, y: size * y)) }
        p.addRect(CGRect(x: size * 0.50, y: size * 0.36, width: size * 0.24, height: size * 0.28))
        for x in [CGFloat(0.54), CGFloat(0.61), CGFloat(0.68)] { p.move(to: CGPoint(x: size * x, y: size * 0.62)); p.addLine(to: CGPoint(x: size * (x + 0.04), y: size * 0.38)) }
        p.move(to: CGPoint(x: size * 0.74, y: size * 0.43)); p.addLine(to: CGPoint(x: size * 0.96, y: size * 0.43)); p.addLine(to: CGPoint(x: size * 0.96, y: size * 0.57)); p.addLine(to: CGPoint(x: size * 0.74, y: size * 0.57))
        return stroke(p, size: size)
    }
    private func priming(size: CGFloat, phase: Double, animated: Bool) -> some View {
        var p = Path()
        p.move(to: CGPoint(x: size * 0.18, y: size * 0.72)); p.addLine(to: CGPoint(x: size * 0.58, y: size * 0.31)); p.addLine(to: CGPoint(x: size * 0.76, y: size * 0.26)); p.addLine(to: CGPoint(x: size * 0.83, y: size * 0.34)); p.addLine(to: CGPoint(x: size * 0.78, y: size * 0.50)); p.addLine(to: CGPoint(x: size * 0.38, y: size * 0.86)); p.addLine(to: CGPoint(x: size * 0.18, y: size * 0.72))
        p.move(to: CGPoint(x: size * 0.73, y: size * 0.27)); p.addLine(to: CGPoint(x: size * 0.85, y: size * 0.16)); p.addLine(to: CGPoint(x: size * 0.93, y: size * 0.24)); p.addLine(to: CGPoint(x: size * 0.82, y: size * 0.35))
        p.addEllipse(in: CGRect(x: size * 0.45, y: size * 0.46, width: size * 0.10, height: size * 0.10))
        return ZStack {
            stroke(p, size: size)
            Image(systemName: "drop.fill").font(.system(size: size * 0.18))
                .offset(x: -size * 0.30, y: size * (0.32 + (animated ? CGFloat(phase) * 0.10 : 0)))
                .opacity(animated ? 1 - phase * 0.65 : 1)
        }.frame(width: size, height: size)
    }
    private func purge(size: CGFloat) -> some View {
        var p = Path()
        p.move(to: CGPoint(x: size * 0.13, y: size * 0.49)); p.addCurve(to: CGPoint(x: size * 0.74, y: size * 0.24), control1: CGPoint(x: size * 0.14, y: size * 0.23), control2: CGPoint(x: size * 0.42, y: size * 0.24))
        p.move(to: CGPoint(x: size * 0.63, y: size * 0.13)); p.addLine(to: CGPoint(x: size * 0.77, y: size * 0.24)); p.addLine(to: CGPoint(x: size * 0.63, y: size * 0.35))
        p.move(to: CGPoint(x: size * 0.87, y: size * 0.51)); p.addCurve(to: CGPoint(x: size * 0.26, y: size * 0.76), control1: CGPoint(x: size * 0.86, y: size * 0.77), control2: CGPoint(x: size * 0.58, y: size * 0.76))
        p.move(to: CGPoint(x: size * 0.37, y: size * 0.65)); p.addLine(to: CGPoint(x: size * 0.23, y: size * 0.76)); p.addLine(to: CGPoint(x: size * 0.37, y: size * 0.87))
        return stroke(p, size: size)
    }
}
