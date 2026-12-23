import SwiftUI
import UIKit

/// Only a new touch-down can arm a hold. Time never depends on the frame rate.
struct PowerHold {
    static let duration: TimeInterval = 3
    private var start: TimeInterval?
    var active: Bool { start != nil }

    mutating func begin(at time: TimeInterval) {
        guard !active else { return }
        start = time
    }

    mutating func cancel() { start = nil }

    mutating func advance(at time: TimeInterval, inside: Bool) -> CGFloat {
        guard let start, inside else {
            cancel()
            return 0
        }
        let fraction = max(0, (time - start) / Self.duration)
        if fraction >= 1 { cancel(); return 1 }
        return CGFloat(fraction)
    }
}

/// A UIKit touch surface keeps the original finger through moves and UIKit
/// cancellations. A tap, release or accessibility activation cannot send power.
final class PowerTouchView: UIView {
    private let fill = CALayer()
    private var hold = PowerHold()
    private var clock: CADisplayLink?
    private var deadline: Timer?
    private weak var finger: UITouch?
    private var device: SavedDevice?
    private var action: (() -> Void)?
    private let impact = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        fill.backgroundColor = UIColor.white.withAlphaComponent(0.20).cgColor
        layer.addSublayer(fill)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelHold),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    #if DEBUG && targetEnvironment(simulator)
    // Render a deterministic frame in the demo gallery without arming a command.
    override func layoutSubviews() {
        super.layoutSubviews()
        let flags = ProcessInfo.processInfo.arguments
        guard device == nil, flags.contains("-ui-mock-api"), flags.contains("-ui-preview-dashboard"),
              flags.contains("-ui-power-half") else { return }
        var sample = PowerHold()
        sample.begin(at: 0)
        show(sample.advance(at: 1.5, inside: true))
    }
    #endif

    func configure(device: SavedDevice?, enabled: Bool, action: @escaping () -> Void) {
        let sameDevice: Bool
        if let previous = self.device, let device {
            sameDevice = previous.sameAddress(as: device)
        } else {
            sameDevice = self.device == nil && device == nil
        }
        if !enabled || !sameDevice { cancelHold() }
        self.device = device
        self.action = enabled ? action : nil
        isUserInteractionEnabled = enabled
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { cancelHold() }
        super.willMove(toWindow: newWindow)
    }

    private func show(_ fraction: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
        CATransaction.commit()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, finger == nil, action != nil,
              bounds.contains(touch.location(in: self)) else { return }
        finger = touch
        beginHold(at: touch.timestamp)
        let display = CADisplayLink(target: self, selector: #selector(tick))
        clock = display
        display.add(to: .main, forMode: .common)
        // Do not wait for the next screen refresh at the three-second boundary.
        let delay = touch.timestamp + PowerHold.duration - ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: max(0, delay), target: self, selector: #selector(tick),
                          userInfo: nil, repeats: false)
        deadline = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        let samples = event?.coalescedTouches(for: finger) ?? [finger]
        if samples.contains(where: { !bounds.contains($0.location(in: self)) }) { cancelHold() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelHold() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { cancelHold() }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
        deadline?.invalidate()
        deadline = nil
    }

    @objc func cancelHold() {
        stopClock()
        finger = nil
        hold.cancel()
        show(0)
    }

    @objc private func tick() {
        guard let finger, window?.windowScene?.activationState == .foregroundActive,
              finger.phase == .began || finger.phase == .moved || finger.phase == .stationary
        else { cancelHold(); return }
        advanceHold(at: ProcessInfo.processInfo.systemUptime, inside: bounds.contains(finger.location(in: self)))
    }

    func beginHold(at time: TimeInterval) {
        guard action != nil, !hold.active else { return }
        hold.begin(at: time)
        impact.impactOccurred()
    }

    func advanceHold(at time: TimeInterval, inside: Bool) {
        guard hold.active else { return }
        let fraction = hold.advance(at: time, inside: inside)
        guard hold.active || fraction == 1, let action else { cancelHold(); return }
        show(fraction)
        guard fraction == 1 else { return }
        stopClock()
        impact.impactOccurred()
        action()
    }
}

private struct PowerTouchSurface: UIViewRepresentable {
    let device: SavedDevice?
    let enabled: Bool
    let action: () -> Void
    func makeUIView(context: Context) -> PowerTouchView { PowerTouchView(frame: .zero) }
    func updateUIView(_ uiView: PowerTouchView, context: Context) {
        uiView.configure(device: device, enabled: enabled, action: action)
    }
    static func dismantleUIView(_ uiView: PowerTouchView, coordinator: ()) { uiView.cancelHold() }
}

struct PowerHoldButton: View {
    let layout: DashboardLayout
    let stop: Bool
    var device: SavedDevice? = nil
    var pending: String? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var phase
    @State private var visible = true

    var body: some View {
        let title = pending ?? (stop ? "Остановить отопитель" : "Запустить отопитель")
        let canHold = visible && enabled && phase == .active && pending == nil
        let shape = RoundedRectangle(cornerRadius: layout.radius)
        DashboardPowerBackground(layout: layout, stop: stop)
            .overlay {
                if pending != nil {
                    Color.white.opacity(0.20)
                } else {
                    PowerTouchSurface(device: device, enabled: canHold, action: action)
                        .id(stop)
                }
            }
            .overlay {
                VStack(spacing: 1) {
                    Text(verbatim: title)
                        .font(.system(size: 43 * layout.x, weight: .bold))
                    if pending == nil {
                        Text("Удерживайте 3 сек.")
                            .font(.system(size: max(11, 25 * layout.x), weight: .medium))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.72).padding(.horizontal, 8)
                .foregroundStyle(.white).shadow(color: .black.opacity(0.38), radius: 1, y: 1)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity).frame(height: layout.action)
            .clipShape(shape).contentShape(shape)
            .opacity(enabled || pending != nil ? 1 : 0.48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityHint(canHold ? "Удерживайте 3 сек." : "")
            .accessibilityAddTraits(.isButton)
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}
