import AVFoundation
import SwiftUI
import Vision
import VisionKit
import UIKit

/// Presented only after the user chooses the QR import on the setup screen.
struct SmartLifeScanner: View {
    let onScan: (String) -> Void

    var body: some View { QRScanner(purpose: .smartLife, onScan: onScan) }
}

struct QRScanner: View {
    enum Purpose {
        case smartLife, heaterAccount

        func accepts(_ payload: String) -> Bool {
            switch self {
            case .smartLife:
                return payload.hasPrefix("HSL1.") && (6...2048).contains(payload.utf8.count)
                    && payload.utf8.allSatisfy { (33...126).contains($0) }
            case .heaterAccount:
                return AccountTransferCode(payload) != nil
            }
        }
    }

    let purpose: Purpose
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var camera: Camera = .checking
    @State private var invalidCode = false
    @State private var finished = false

    private enum Camera { case checking, ready, denied, unavailable }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if phase != .active || finished {
                    Color.clear
                } else {
                    switch camera {
                    case .checking:
                        ProgressView("Проверяем доступ к камере…")
                    case .denied:
                        ContentUnavailableView("Камера отключена", systemImage: "camera.fill",
                            description: Text(purpose == .heaterAccount
                                ? "Разрешите «Отопителю» доступ к камере в настройках iPhone."
                                : "Разрешите «Отопителю» доступ к камере в настройках iPhone или закройте сканер и введите данные вручную."))
                    case .unavailable:
                        ContentUnavailableView("Сканер недоступен", systemImage: "qrcode.viewfinder",
                            description: Text(purpose == .heaterAccount
                                ? "Проверьте доступность камеры и попробуйте ещё раз."
                                : "Закройте сканер и введите данные вручную."))
                    case .ready:
                        QRCamera(purpose: purpose) { event in
                            guard !finished else { return }
                            switch event {
                            case .unavailable: camera = .unavailable
                            case .wrongCode: invalidCode = true
                            case .scanned(let payload):
                                finished = true
                                onScan(payload)
                                dismiss()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                        .accessibilityHidden(true)
                        Text(instructions)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(invalidCode ? Color.orange : .white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.03, green: 0.07, blue: 0.12).ignoresSafeArea())
            .navigationTitle(purpose == .heaterAccount ? "Вход по QR-коду" : "Импорт Smart Life")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        finished = true
                        dismiss()
                    }
                }
            }
            .task(id: phase) {
                guard phase == .active, !finished else { return }
                guard DataScannerViewController.isSupported, AVCaptureDevice.default(for: .video) != nil else {
                    camera = .unavailable
                    return
                }
                if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                }
                guard !Task.isCancelled, !finished else { return }
                guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                    camera = .denied
                    return
                }
                camera = DataScannerViewController.isAvailable ? .ready : .unavailable
            }
        }
        .preferredColorScheme(.dark)
    }

    private var instructions: String {
        switch purpose {
        case .heaterAccount:
            return invalidCode
                ? "Этот QR-код не подходит. Нужен одноразовый код входа в «Отопитель»."
                : "Наведите камеру на одноразовый QR-код, который вы получили от администратора."
        case .smartLife:
            return invalidCode
                ? "Этот QR-код не подходит. Покажите код переноса из «Отопителя»."
                : "Наведите камеру на QR-код переноса Smart Life на компьютере."
        }
    }
}

private struct QRCamera: UIViewControllerRepresentable {
    enum Event { case scanned(String), wrongCode, unavailable }
    let purpose: QRScanner.Purpose
    let report: (Event) -> Void

    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        host.purpose = purpose
        host.report = report
        return host
    }

    func updateUIViewController(_ host: Host, context: Context) {
        host.report = report
    }

    static func dismantleUIViewController(_ host: Host, coordinator: ()) {
        host.stop()
        host.report = nil
    }

    final class Host: UIViewController, DataScannerViewControllerDelegate {
        var purpose: QRScanner.Purpose?
        var report: ((Event) -> Void)?
        private let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .accurate, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true,
            isGuidanceEnabled: false, isHighlightingEnabled: false
        )

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            scanner.delegate = self
            do { try scanner.startScanning() }
            catch { stop(); report?(.unavailable) }
        }

        override func viewWillDisappear(_ animated: Bool) {
            stop()
            super.viewWillDisappear(animated)
        }

        func stop() {
            scanner.delegate = nil
            scanner.stopScanning()
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            stop()
            report?(.unavailable)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard dataScanner.isScanning, view.window?.windowScene?.activationState == .foregroundActive else { return }
            for case .barcode(let barcode) in items {
                guard let payload = barcode.payloadStringValue, purpose?.accepts(payload) == true else {
                    report?(.wrongCode)
                    continue
                }
                stop()
                report?(.scanned(payload))
                return
            }
        }
    }
}
