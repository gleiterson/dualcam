import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

/// Recorta e redimensiona um quadro da câmera para o quadro gravado.
/// Fica separado do motor para o teste do build (testes/imagem) medir este mesmo código.
final class FrameRenderer {
    /// Formato em que o codificador trabalha: evita a conversão extra de passar por BGRA.
    static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

    /// Cor padrão de vídeo HD (Rec. 709), marcada em cada quadro.
    private static let colorTags: [CFString: CFString] = [
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
    ]

    let context = CIContext(options: [.cacheIntermediates: false])
    /// O mesmo espaço de cor que as marcas acima descrevem.
    private let colorSpace: CGColorSpace = CVImageBufferCreateColorSpaceFromAttachments(FrameRenderer.colorTags as CFDictionary)?
        .takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.itur_709)!

    /// `crop`: recorte com origem no topo à esquerda; o resultado ocupa (0, 0, size).
    func compose(_ image: CIImage, crop r: CGRect, to size: CGSize, mirror: Bool) -> CIImage {
        // Core Image tem origem embaixo à esquerda: inverte o Y do recorte.
        let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
        let sx = size.width / ciRect.width, sy = size.height / ciRect.height
        var out: CIImage
        if sx == 1, sy == 1 {
            // Sem mudar o tamanho: só recorta.
            out = image.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
        } else {
            // Lanczos guarda o detalhe fino que a redução rápida do Core Image perde. Ele não aceita fração
            // de pixel na posição, e mover a imagem antes ou depois em fração a borraria: a fração sai
            // da própria escala (veja `Phase`).
            let x = Phase(start: ciRect.minX, scale: sx), y = Phase(start: ciRect.minY, scale: sy)
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = image
                .clampedToExtent()      // sem borda escura nas beiradas
                .cropped(to: ciRect.insetBy(dx: -64, dy: -64).integral)
                .transformed(by: CGAffineTransform(translationX: -x.source, y: -y.source))
            lanczos.scale = Float(sy)
            lanczos.aspectRatio = Float(sx / sy)
            out = (lanczos.outputImage ?? image)
                .transformed(by: CGAffineTransform(translationX: -x.output, y: -y.output))
        }
        if mirror {
            out = out.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -size.width, y: 0))
        }
        return out
    }

    /// Posição com fração de pixel usando só deslocamentos inteiros: anda `source` px antes da escala e
    /// `output` px depois. O recorte começa em source + output / escala. Na faixa em 4K (escala 8/9),
    /// cada px de saída vale 1,125 px do original, o que dá passos de 1/8 de pixel.
    struct Phase {
        var source: CGFloat
        var output: CGFloat = 0

        init(start: CGFloat, scale: CGFloat) {
            source = start.rounded()
            var best = abs(start - source)
            for m in 1..<32 where best > 0.001 {
                let wanted = start - CGFloat(m) / scale
                let error = abs(wanted - wanted.rounded())
                if error < best - 0.001 { best = error; source = wanted.rounded(); output = CGFloat(m) }
            }
        }
    }

    /// Igual ao `render`, mas não espera a placa de vídeo: dá para adiantar o próximo quadro enquanto ela
    /// trabalha neste. Antes de usar `output`, chamar `waitUntilCompleted()`.
    func start(_ image: CIImage, crop: CGRect, into output: CVPixelBuffer, size: CGSize) throws -> CIRenderTask {
        CVBufferSetAttachments(output, Self.colorTags as CFDictionary, .shouldPropagate)
        let target = CIRenderDestination(pixelBuffer: output)
        target.colorSpace = colorSpace
        return try context.startTask(toRender: compose(image, crop: crop, to: size, mirror: false),
                                     from: CGRect(origin: .zero, size: size), to: target, at: .zero)
    }

    func render(_ image: CIImage, crop: CGRect, into output: CVPixelBuffer, size: CGSize, mirror: Bool) {
        CVBufferSetAttachments(output, Self.colorTags as CFDictionary, .shouldPropagate)
        context.render(compose(image, crop: crop, to: size, mirror: mirror), to: output,
                       bounds: CGRect(origin: .zero, size: size), colorSpace: colorSpace)
    }
}
