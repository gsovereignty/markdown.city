import SwiftUI
import UIKit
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
            Text("Pair device").font(.headline)
            QRCodeImageView(payload: payload, size: 260)
                .accessibilityIdentifier("qr-image")
            Text("Contains your secret key (nsec). Scan only on a device you trust.")
                .font(.caption)
                .foregroundColor(.red)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("qr-warning-text")
            Button("Close") { onClose() }
                .accessibilityIdentifier("qr-close-button")
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color(uiColor: .systemBackground))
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

struct IOSCameraPreview: UIViewRepresentable {
    let controller: QRScannerController

    final class PreviewUIView: UIView {
        weak var previewLayer: AVCaptureVideoPreviewLayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            previewLayer?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> UIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        let preview = AVCaptureVideoPreviewLayer(session: controller.session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        view.previewLayer = preview
        controller.previewLayer = preview
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? PreviewUIView)?.previewLayer?.frame = uiView.bounds
    }
}

struct QRScannerSheet: View {
    let onClose: () -> Void
    let onScanned: (String) -> Void
    @StateObject private var model = QRScannerModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text("Scan pairing QR")
                        .font(.headline)
                        .foregroundColor(.white)
                    Spacer()
                    Button("Close") {
                        model.stop()
                        onClose()
                    }
                    .foregroundColor(.white)
                    .accessibilityIdentifier("scanner-close-button")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                Group {
                    switch model.state {
                    case .requesting:
                        ProgressView("Requesting camera access…")
                            .tint(.white)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .unauthorized:
                        VStack(spacing: 12) {
                            Text("Camera access is denied. Allow camera access in Settings to scan a pairing QR code.")
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                                .accessibilityIdentifier("qr-scanner-permission")
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .unavailable(let message):
                        Text(message)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("qr-scanner-unavailable")
                    case .scanning:
                        IOSCameraPreview(controller: model.controller)
                            .frame(maxWidth: .infinity)
                            .frame(height: 420)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 16)
                            .accessibilityIdentifier("qr-preview")
                    }
                }
                Text("Point the camera at the QR code shown on your other device.")
                    .font(.caption)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
        }
        .onAppear { model.start(onCode: onScanned) }
        .onDisappear { model.stop() }
    }
}
