#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import MarkdownCityCore

enum PairingSheet: String, Identifiable {
    case showQR
    case scanQR
    var id: String { rawValue }
}

/// Renders the pairing QR payload with CoreImage and an explicit secret-key warning.
struct QRCodeImageView: View {
    let payload: String
    let size: CGFloat

    var body: some View {
        if let cg = QRCodeRenderer.makeCGImage(for: payload, scale: 10) {
            Image(decorative: cg, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Text("QR unavailable")
                .frame(width: size, height: size)
        }
    }
}

struct PairingQRSheet: View {
    let payload: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Pair device").font(.title3).bold()
            QRCodeImageView(payload: payload, size: 260)
                .accessibilityIdentifier("qr-image")
            Text("Contains your secret key (nsec). Scan only on a device you trust.")
                .font(.caption)
                .foregroundColor(.red)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("qr-warning-text")
            Button("Close") { onClose() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("qr-close-button")
        }
        .padding(20)
        .frame(width: 340)
    }
}

final class QRScannerController: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    var previewLayer: AVCaptureVideoPreviewLayer?
    var onCode: ((String) -> Void)?
    private let sessionQueue = DispatchQueue(label: "city.markdown.qr.session")
    private var configured = false
    private var delivered = false

    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.configured { self.configure() }
            if self.configured && !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() {
        session.beginConfiguration()
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
            configured = true
        }
        session.commitConfiguration()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered,
              let code = metadataObjects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first(where: { $0.type == .qr })?.stringValue,
              !code.isEmpty else { return }
        delivered = true
        stop()
        onCode?(code)
    }
}

final class QRScannerModel: ObservableObject {
    enum State {
        case requesting
        case unauthorized
        case unavailable(String)
        case scanning
    }

    @Published var state: State = .requesting
    let controller = QRScannerController()

    func start(onCode: @escaping (String) -> Void) {
        controller.onCode = onCode
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            guard AVCaptureDevice.default(for: .video) != nil else {
                state = .unavailable("No camera available on this device.")
                return
            }
            state = .scanning
            controller.start()
        case .notDetermined:
            state = .requesting
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted {
                        guard AVCaptureDevice.default(for: .video) != nil else {
                            self.state = .unavailable("No camera available on this device.")
                            return
                        }
                        self.state = .scanning
                        self.controller.start()
                    } else {
                        self.state = .unauthorized
                    }
                }
            }
        case .denied, .restricted:
            state = .unauthorized
        @unknown default:
            state = .unavailable("Camera is unavailable.")
        }
    }

    func stop() { controller.stop() }
}

struct MacCameraPreview: NSViewRepresentable {
    let controller: QRScannerController

    final class PreviewNSView: NSView {
        override func layout() {
            super.layout()
            layer?.frame = bounds
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = PreviewNSView()
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: controller.session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer = preview
        controller.previewLayer = preview
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        controller.previewLayer?.frame = nsView.bounds
    }
}

struct QRScannerSheet: View {
    let onClose: () -> Void
    let onScanned: (String) -> Void
    @StateObject private var model = QRScannerModel()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Scan pairing QR").font(.headline)
                Spacer()
                Button("Close") {
                    model.stop()
                    onClose()
                }
                .accessibilityIdentifier("scanner-close-button")
            }
            Group {
                switch model.state {
                case .requesting:
                    ProgressView("Requesting camera access…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .unauthorized:
                    VStack(spacing: 10) {
                        Text("Camera access is denied. Allow camera access in System Settings to scan a pairing QR code.")
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("qr-scanner-permission")
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .unavailable(let message):
                    Text(message)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("qr-scanner-unavailable")
                case .scanning:
                    MacCameraPreview(controller: model.controller)
                        .frame(width: 360, height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("qr-preview")
                }
            }
            Text("Point the camera at the QR code shown on your other device.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(width: 420, height: 420)
        .onAppear { model.start(onCode: onScanned) }
        .onDisappear { model.stop() }
    }
}
#endif
