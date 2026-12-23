import XCTest
import SwiftUI
import UIKit
@testable import Heater

final class PowerHoldInteractionTests: XCTestCase {
    @MainActor func testExactDeadlineSingleDeliveryAndNewTouch() {
        let surface = PowerTouchView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        var sent = 0
        surface.configure(device: nil, enabled: true) { sent += 1 }
        surface.beginHold(at: 10)
        surface.advanceHold(at: 11.5, inside: true)
        XCTAssertEqual(surface.layer.sublayers?.first?.frame.width, 180)
        surface.advanceHold(at: 12.999, inside: true)
        XCTAssertEqual(sent, 0)
        surface.advanceHold(at: 13, inside: true)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(surface.layer.sublayers?.first?.frame.width, 360)
        surface.advanceHold(at: 16, inside: true)
        XCTAssertEqual(sent, 1)
        surface.cancelHold()
        surface.beginHold(at: 17)
        surface.advanceHold(at: 20, inside: true)
        XCTAssertEqual(sent, 2)
    }

    @MainActor func testAllCancellationsRequireANewFullHold() {
        let original = SavedDevice(name: "Первый", host: "192.0.2.1")
        var changed = original
        changed.cloudDeviceID = "another"
        let surface = PowerTouchView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        var sent = 0
        let action: () -> Void = { sent += 1 }
        for cancel in [
            { surface.cancelHold() },
            { surface.advanceHold(at: 12, inside: false) },
            { NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil) },
            { surface.willMove(toWindow: nil) },
            { surface.configure(device: original, enabled: false, action: action) },
            { surface.configure(device: changed, enabled: true, action: action) }
        ] {
            surface.configure(device: original, enabled: true, action: action)
            surface.beginHold(at: 10)
            surface.advanceHold(at: 11.5, inside: true)
            XCTAssertEqual(surface.layer.sublayers?.first?.frame.width, 180)
            cancel()
            XCTAssertEqual(surface.layer.sublayers?.first?.frame.width, 0)
            surface.configure(device: original, enabled: true, action: action)
            surface.advanceHold(at: 15, inside: true)
            surface.beginHold(at: 16)
            surface.advanceHold(at: 18.99, inside: true)
            surface.cancelHold()
            XCTAssertEqual(sent, 0)
        }
    }

    @MainActor func testBothButtonFillsInSimulator() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let layout = DashboardLayout(size: window.bounds.size)
        let screen = VStack(spacing: 20) {
            ForEach([false, true], id: \.self) { stop in
                PowerHoldButton(layout: layout, stop: stop) { XCTFail("No command at the midpoint") }
            }
        }
        .padding(.horizontal, layout.inset)
        .background(DashboardBackdrop())
        // A separate UIKit hosting window has no SwiftUI WindowGroup to supply this.
        .environment(\.scenePhase, .active)
        window.rootViewController = UIHostingController(rootView: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        func find(_ parent: UIView) -> [PowerTouchView] {
            if let surface = parent as? PowerTouchView { return [surface] }
            return parent.subviews.flatMap { find($0) }
        }
        let buttons = find(window)
        XCTAssertEqual(buttons.count, 2)
        for button in buttons {
            XCTAssertTrue(button.isUserInteractionEnabled)
            button.beginHold(at: 10)
            button.advanceHold(at: 11.5, inside: true)
            let bar = try XCTUnwrap(button.layer.sublayers?.first)
            XCTAssertGreaterThan(button.bounds.width, 200)
            XCTAssertEqual(bar.frame.minX, 0)
            XCTAssertEqual(bar.frame.width, button.bounds.width / 2, accuracy: 0.5)
            XCTAssertEqual(button.bounds.height, layout.action, accuracy: 1)
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Power-half-1.5s"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
