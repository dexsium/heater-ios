import SwiftUI
import UIKit

/// Touch-down previews immediately. Only a horizontal drag claims the gesture,
/// leaving vertical drags to the enclosing SwiftUI ScrollView.
struct SensorChartScrubber: UIViewRepresentable {
    let select: (CGFloat) -> Void

    final class Scrub: UIGestureRecognizer {
        var select: ((CGFloat) -> Void)?
        private var start: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard start == nil, touches.count == 1, let touch = touches.first, let view else {
                state = state == .possible ? .failed : .cancelled
                return
            }
            let point = touch.location(in: view)
            start = point
            select?(point.x)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let start, let point = touches.first?.location(in: view) else { return }
            if state == .possible {
                let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
                if max(dx, dy) >= 4 {
                    guard dx > dy else { state = .failed; return }
                    state = .began
                }
            } else if state == .began || state == .changed {
                state = .changed
            } else {
                return
            }
            select?(point.x)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            // Keep the last selected time even for a stationary tap.
            if state == .began || state == .changed {
                if let touch = touches.first { select?(touch.location(in: view).x) }
                state = .ended
            } else if state == .possible {
                state = .failed
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = state == .possible ? .failed : .cancelled
        }

        override func reset() {
            super.reset()
            start = nil
        }
    }

    func makeCoordinator() -> Scrub { Scrub(target: nil, action: nil) }

    func makeUIView(context: Context) -> UIView {
        let surface = UIView()
        surface.backgroundColor = .clear
        surface.addGestureRecognizer(context.coordinator)
        return surface
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.select = select
    }
}
