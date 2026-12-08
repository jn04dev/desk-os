import AVFoundation
import SwiftUI

struct QRCodeScannerSheet: View {
    let onCodeScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let errorText {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(palette.inkSecondary)
                        Text(errorText)
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                } else {
                    QRCameraPreview(
                        onCode: { code in
                            DeskHaptics.success()
                            onCodeScanned(code)
                        },
                        onError: { err in
                            errorText = err
                        }
                    )
                    .ignoresSafeArea()

                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(palette.accent, lineWidth: 2.5)
                        .frame(width: 240, height: 240)
                        .shadow(color: palette.accent.opacity(0.35), radius: 12)
                }
            }
            .navigationTitle("Scan Pairing QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct QRCameraPreview: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCode = onCode
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRMetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let onDetected: @Sendable (String) -> Void

    init(onDetected: @escaping @Sendable (String) -> Void) {
        self.onDetected = onDetected
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue,
              !value.isEmpty
        else { return }
        onDetected(value)
    }
}

private final class CaptureSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
}

@MainActor
private final class QRScannerViewController: UIViewController {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let sessionQueue = DispatchQueue(label: "dev.jn04.desk.ios.qr", qos: .userInitiated)
    private let sessionBox = CaptureSessionBox()
    private var metadataRelay: QRMetadataRelay?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didScan = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?("Camera is unavailable on this device. Paste the pairing code instead.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard sessionBox.session.canAddInput(input) else {
                onError?("Could not initialize camera input.")
                return
            }
            sessionBox.session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard sessionBox.session.canAddOutput(output) else {
                onError?("Could not initialize QR metadata reader.")
                return
            }
            sessionBox.session.addOutput(output)

            let relay = QRMetadataRelay { [weak self] value in
                Task { @MainActor [weak self] in
                    self?.handleScannedCode(value)
                }
            }
            self.metadataRelay = relay
            output.setMetadataObjectsDelegate(relay, queue: sessionQueue)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: sessionBox.session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.layer.bounds
            view.layer.addSublayer(preview)
            self.previewLayer = preview
        } catch {
            onError?(error.localizedDescription)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let box = sessionBox
        sessionQueue.async {
            if !box.session.isRunning {
                box.session.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let box = sessionBox
        sessionQueue.async {
            if box.session.isRunning {
                box.session.stopRunning()
            }
        }
    }

    private func handleScannedCode(_ value: String) {
        guard !didScan else { return }
        didScan = true
        let box = sessionBox
        sessionQueue.async {
            if box.session.isRunning {
                box.session.stopRunning()
            }
        }
        onCode?(value)
    }
}
