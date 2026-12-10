import SwiftUI
import AVFoundation
import AVKit

/// Preview ao vivo da câmera (em retrato). Também liga os botões de volume para gravar.
struct CameraPreview: UIViewRepresentable {
    let engine: CameraEngine
    /// Muda a cada reconfiguração (troca de câmera), para reaplicar a rotação do preview.
    var configVersion: Int = 0
    /// Chamado quando um botão de volume (ou o botão Câmera) é apertado.
    var onHardwareButton: (() -> Void)?

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = engine.session
        view.previewLayer.videoGravity = .resizeAspectFill
        engine.previewLayer = view.previewLayer
        view.installCaptureButtons { context.coordinator.fire() }
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        context.coordinator.action = onHardwareButton
        uiView.applyRotation()
        // A conexão do preview é recriada ao trocar de câmera: tenta de novo logo em seguida.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { uiView.applyRotation() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var action: (() -> Void)?
        func fire() { action?() }
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    private var observation: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Quando a sessão troca a conexão (outra câmera), reaplica a rotação.
        observation = previewLayer.observe(\.connection, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyRotation() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não usado") }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyRotation()
    }

    /// Preview sempre em pé; a frontal aparece espelhada (como um espelho, igual ao app Câmera).
    func applyRotation() {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoRotationAngleSupported(90), connection.videoRotationAngle != 90 {
            connection.videoRotationAngle = 90
        }
    }

    /// Botões de volume / botão Câmera disparam a gravação (iOS 17.2+).
    func installCaptureButtons(_ handler: @escaping () -> Void) {
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { event in
                if event.phase == .ended { handler() }
            }
            interaction.isEnabled = true
            addInteraction(interaction)
        }
    }
}
