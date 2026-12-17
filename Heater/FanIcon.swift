import SwiftUI

// The animation illustrates the heater stage; it is not fan telemetry.
struct FanIcon: View {
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(paused: !spinning || reduceMotion || scenePhase != .active)) { context in
            let angle = spinning && !reduceMotion ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360 : 0
            Image(systemName: "fan")
                .rotationEffect(.degrees(angle))
                .accessibilityHidden(true)
        }
    }
}
