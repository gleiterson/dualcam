import CoreImage
import CoreVideo

/// Recorta e redimensiona um quadro da câmera para o quadro gravado.
/// Fica separado do motor para o teste do build (testes/imagem) medir este mesmo código.
final class FrameRenderer {
    let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `crop`: recorte com origem no topo à esquerda; o resultado ocupa (0, 0, size).
    func compose(_ image: CIImage, crop r: CGRect, to size: CGSize, mirror: Bool) -> CIImage {
        // Core Image tem origem embaixo à esquerda: inverte o Y do recorte.
        let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
        var out = image
            .clampedToExtent()      // recorte com fração de pixel sem borda escura; `bounds` corta no fim
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / ciRect.width, y: size.height / ciRect.height))
        if mirror {
            out = out.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -size.width, y: 0))
        }
        return out
    }

    func render(_ image: CIImage, crop: CGRect, into output: CVPixelBuffer, size: CGSize, mirror: Bool) {
        context.render(compose(image, crop: crop, to: size, mirror: mirror), to: output,
                       bounds: CGRect(origin: .zero, size: size), colorSpace: colorSpace)
    }
}
