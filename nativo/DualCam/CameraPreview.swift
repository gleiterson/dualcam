import SwiftUI
import AVFoundation

/// Preview ao vivo da câmera, girado para retrato.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Muda a cada reconfiguração (troca de câmera), para reaplicar a rotação do preview.
    var configVersion: Int = 0

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.applyRotation()
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyRotation()
    }

    func applyRotation() {
        guard let connection = previewLayer.connection,
              connection.isVideoRotationAngleSupported(90),
              connection.videoRotationAngle != 90 else { return }
        connection.videoRotationAngle = 90
    }
}
