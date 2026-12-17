import SwiftUI

// Drawn as scalable line art inspired by segment LCD heater controllers.
struct ComponentIcon: View {
    enum Kind { case pump, glowPlug }
    let kind: Kind
    var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(paused: !pulsing || reduceMotion || scenePhase != .active)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.0)
            let opacity = pulsing && !reduceMotion ? (phase < 0.5 ? 1.0 : 0.35) : 1.0
            GeometryReader { geometry in
                let size = min(geometry.size.width, geometry.size.height)
                Path { path in
                    func line(_ points: [(CGFloat, CGFloat)]) {
                        guard let first = points.first else { return }
                        path.move(to: CGPoint(x: first.0 * size, y: first.1 * size))
                        for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0 * size, y: point.1 * size)) }
                    }
                    switch kind {
                    case .pump:
                        line([(0.12,0.68),(0.88,0.68),(0.88,0.82),(0.12,0.82),(0.12,0.68)])
                        line([(0.22,0.68),(0.22,0.32),(0.33,0.32),(0.33,0.17),(0.43,0.17),(0.43,0.68)])
                        line([(0.57,0.68),(0.57,0.32),(0.67,0.32),(0.67,0.17),(0.78,0.17),(0.78,0.68)])
                        line([(0.08,0.75),(0.02,0.75)])
                        line([(0.88,0.75),(0.98,0.75)])
                        line([(0.30,0.49),(0.35,0.49)])
                        line([(0.65,0.49),(0.70,0.49)])
                    case .glowPlug:
                        line([(0.10,0.42),(0.22,0.42),(0.22,0.30),(0.43,0.30),(0.43,0.70),(0.22,0.70),(0.22,0.58),(0.10,0.58),(0.10,0.42)])
                        line([(0.43,0.36),(0.55,0.36),(0.55,0.64),(0.43,0.64)])
                        line([(0.55,0.40),(0.70,0.40),(0.70,0.60),(0.55,0.60)])
                        line([(0.70,0.50),(0.91,0.50),(0.91,0.43),(0.98,0.43)])
                        line([(0.30,0.23),(0.30,0.30)])
                        line([(0.31,0.70),(0.31,0.77)])
                    }
                }.stroke(style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round, lineJoin: .round))
            }.frame(width: 28, height: 28).opacity(opacity).accessibilityHidden(true)
        }
    }
}
