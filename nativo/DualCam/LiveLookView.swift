import AVFoundation
import CoreImage
import Metal
import UIKit

/// Desenha a câmera com LUT por cima do visor. Sem LUT fica escondida e não gasta nada.
final class LiveLookView: UIView {
    private let metalLayer: CAMetalLayer
    private let queue: MTLCommandQueue?
    private let context: CIContext?
    private let filter = LutFilter()
    private let lock = NSLock()
    private var active = false              // protegido por `lock`
    private var pixels = CGSize.zero        // protegido por `lock`

    init() {
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        context = queue.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
        metalLayer = CAMetalLayer()
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        isOpaque = true
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = false       // o Core Image escreve direto na imagem da tela
        metalLayer.colorspace = LutFilter.colorSpace
        layer.addSublayer(metalLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não usado") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? 3
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        if size.width > 0, size.height > 0 { metalLayer.drawableSize = size }
        CATransaction.commit()
        lock.lock(); pixels = size; lock.unlock()
    }

    /// nil = volta ao visor normal. Chamar na main.
    func setLook(_ cube: LutCube?, intensity: Double) {
        filter.set(cube, intensity: intensity)
        lock.lock(); active = cube != nil; lock.unlock()
        if cube == nil { isHidden = true }
    }

    /// Chamado a cada quadro, na fila da segunda saída da câmera.
    func show(_ sample: CMSampleBuffer, mirrored: Bool) {
        lock.lock(); let on = active, size = pixels; lock.unlock()
        guard on, size.width > 0, size.height > 0, let context,
              let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        var image = CIImage(cvPixelBuffer: buffer)
        if image.extent.width > image.extent.height { image = image.oriented(.right) }
        if mirrored { image = image.oriented(.upMirrored) }
        // Preenche a área, como o visor (resizeAspectFill).
        let k = max(size.width / image.extent.width, size.height / image.extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
        image = image.transformed(by: CGAffineTransform(translationX: size.width / 2 - image.extent.midX,
                                                        y: size.height / 2 - image.extent.midY))
        guard let drawable = metalLayer.nextDrawable(), let commands = queue?.makeCommandBuffer() else { return }
        let target = CIRenderDestination(width: drawable.texture.width, height: drawable.texture.height,
                                         pixelFormat: metalLayer.pixelFormat, commandBuffer: commands) { drawable.texture }
        target.colorSpace = LutFilter.colorSpace
        do { _ = try context.startTask(toRender: filter.apply(image), to: target) } catch { return }
        commands.present(drawable)
        commands.commit()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isHidden else { return }
            self.lock.lock(); let still = self.active; self.lock.unlock()
            if still { self.isHidden = false }
        }
    }
}
