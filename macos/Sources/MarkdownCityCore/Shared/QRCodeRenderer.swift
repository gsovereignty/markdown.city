import Foundation
import CoreGraphics
import CoreImage

/// Renders a QR code image for the identity pairing payload using CoreImage (macOS + iOS).
public enum QRCodeRenderer {
    public static func makeCGImage(for payload: String, scale: CGFloat = 10) -> CGImage? {
        let data = Data(payload.utf8)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: nil)
        return context.createCGImage(transformed, from: transformed.extent)
    }
}
