import SwiftUI
import AVFoundation
import AVKit

/// Preview ao vivo da câmera (em retrato). Também liga os botões de volume para gravar.
struct CameraPreview: UIViewRepresentable {
    let engine: CameraEngine
    /// Muda a cada reconfiguração (troca de câmera), para reaplicar a rotação do preview.
    var configVersion: Int = 0
    /// Botão físico apertado: `false` = volume + / botão Controle da Câmera; `true` = volume −.
    var onHardwareButton: ((Bool) -> Void)?

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = engine.session
        view.previewLayer.videoGravity = .resizeAspectFill
        engine.previewLayer = view.previewLayer
        view.engine = engine
        view.installCaptureButtons { secondary in context.coordinator.fire(secondary) }
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        context.coordinator.action = onHardwareButton
        // Só quando a câmera muda: a tela se redesenha por muitos outros motivos.
        guard context.coordinator.version != configVersion else { return }
        context.coordinator.version = configVersion
        uiView.applyRotation()
        // A conexão do preview é recriada ao trocar de câmera: tenta de novo logo em seguida.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { uiView.applyRotation() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var action: ((Bool) -> Void)?
        var version: Int?
        func fire(_ secondary: Bool) { action?(secondary) }
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    private var observation: NSKeyValueObservation?
    weak var engine: CameraEngine?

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

    /// Preview sempre em pé, no ângulo que a Apple calcula para a câmera em uso;
    /// a frontal aparece espelhada (como um espelho, igual ao app Câmera).
    func applyRotation() {
        engine?.applyPreviewRotation()
    }

    /// Botões físicos (iOS 17.2+), como na Câmera do iPhone. Regra do iOS: volume −, botão de Ação
    /// e Controle da Câmera são o "principal" (grava/para); volume + é o "secundário" (gravando, marca).
    /// Controles Bluetooth e a haste dos AirPods chegam pelo mesmo caminho.
    func installCaptureButtons(_ handler: @escaping (Bool) -> Void) {
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction(
                primary: { event in if event.phase == .ended { handler(false) } },
                secondary: { event in if event.phase == .ended { handler(true) } })
            interaction.isEnabled = true
            addInteraction(interaction)
        }
    }
}
