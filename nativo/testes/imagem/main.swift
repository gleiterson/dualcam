// Teste de nitidez da faixa com o código de imagem do app (roda no Mac do build, antes do IPA).
// Grava listras finas de contraste conhecido e mede quanto sobra depois do recorte (1,00 = tudo)
// e se a imagem caiu no lugar certo. Confere também se a cor sai igual à que a câmera entregou
// e se a escolha do formato da câmera pega o melhor.
import CoreImage
import Foundation

let renderer = FrameRenderer()
let plain = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])   // sem mexer na cor
var failures = 0

func fail(_ text: String) {
    failures += 1
    print("::error::\(text)")
}

/// Listras com `period` px por ciclo: deitadas (origem no topo) ou em pé (origem à esquerda).
func stripes(width: Int, height: Int, period: Double, upright: Bool = false) -> CIImage {
    var data = [Float](repeating: 1, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let v = Float(0.5 + 0.4 * sin(2 * .pi * (Double(upright ? x : y) + 0.5) / period))
            for c in 0..<3 { data[(y * width + x) * 4 + c] = v }
        }
    }
    return CIImage(bitmapData: data.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
}

/// Contraste que sobrou e erro de posição (px do original) na saída.
func measure(_ image: CIImage, size: CGSize, period: Double, crop: CGRect, upright: Bool = false) -> (contrast: Double, shift: Double) {
    let w = Int(size.width), h = Int(size.height)
    var out = [Float](repeating: 0, count: w * h * 4)
    out.withUnsafeMutableBytes {
        plain.render(image, toBitmap: $0.baseAddress!, rowBytes: w * 16,
                     bounds: CGRect(origin: .zero, size: size), format: .RGBAf, colorSpace: nil)
    }
    var s = 0.0, c = 0.0, n = 0.0
    for i in 20..<((upright ? w : h) - 20) {
        let source = upright ? Double(crop.minX) + (Double(i) + 0.5) * Double(crop.width) / Double(w)
            : Double(crop.minY) + (Double(i) + 0.5) * Double(crop.height) / Double(h)
        let a = 2 * .pi * source / period
        let v = Double(out[(upright ? h / 2 * w + i : i * w + w / 2) * 4]) - 0.5
        s += v * sin(a); c += v * cos(a); n += 1
    }
    s *= 2 / n; c *= 2 / n
    return ((s * s + c * c).squareRoot() / 0.4, atan2(c, s) / (2 * .pi) * period)
}

/// A redução rápida que o app usava antes: serve de comparação.
func oldCompose(_ image: CIImage, crop r: CGRect, to size: CGSize) -> CIImage {
    image.clampedToExtent()
        .transformed(by: CGAffineTransform(translationX: -r.minX, y: -(image.extent.height - r.maxY)))
        .transformed(by: CGAffineTransform(scaleX: size.width / r.width, y: size.height / r.height))
}

// Mesma redução da faixa em 4K (2160×1214 → 1920×1080), numa tira estreita.
let target = CGSize(width: 192, height: 1080)
for period in [3.0, 4.0, 6.0] {
    let image = stripes(width: 216, height: 1600, period: period)
    var worst = Double.infinity, best = 0.0, worstShift = 0.0, oldWorst = Double.infinity
    for offset in stride(from: 100.0, to: 102.0, by: 0.17) {     // faixa parando em qualquer fração de pixel
        let crop = CGRect(x: 0, y: offset, width: 216, height: 1214)
        let m = measure(renderer.compose(image, crop: crop, to: target, mirror: false), size: target, period: period, crop: crop)
        worst = min(worst, m.contrast); best = max(best, m.contrast); worstShift = max(worstShift, abs(m.shift))
        oldWorst = min(oldWorst, measure(oldCompose(image, crop: crop, to: target), size: target, period: period, crop: crop).contrast)
    }
    print(String(format: "listras de %.0f px: contraste de %.3f a %.3f • erro de posição até %.3f px • antes: a partir de %.3f", period, worst, best, worstShift, oldWorst))
    if worst <= oldWorst { fail("Imagem: a faixa não ficou mais nítida que antes") }
    if period >= 4, worst < 0.9 { fail("Imagem: a faixa perde detalhe fino (\(worst))") }
    if worstShift > 0.1 { fail("Imagem: faixa fora do lugar (\(worstShift) px)") }
}
// De lado (a largura também é reduzida) e espelhado.
do {
    let image = stripes(width: 2160, height: 1300, period: 4, upright: true)
    let crop = CGRect(x: 0, y: 40.3, width: 2160, height: 1214), size = CGSize(width: 1920, height: 1080)
    let m = measure(renderer.compose(image, crop: crop, to: size, mirror: false), size: size, period: 4, crop: crop, upright: true)
    let flipped = renderer.compose(image, crop: crop, to: size, mirror: true)
        .transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -size.width, y: 0))
    let f = measure(flipped, size: size, period: 4, crop: crop, upright: true)
    print(String(format: "de lado: contraste %.3f, erro %.3f px • espelhado: contraste %.3f, erro %.3f px",
                 m.contrast, m.shift, f.contrast, f.shift))
    if m.contrast < 0.9 || abs(m.shift) > 0.1 || f.contrast < 0.9 || abs(f.shift) > 0.1 { fail("Imagem: lado ou espelho errado") }
}

// Cor: quadro como o da câmera (YCbCr de faixa cheia) → quadro gravado (faixa de vídeo).
func buffer(_ format: OSType, _ w: Int, _ h: Int) -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
    return b!
}
for (name, rgb) in [("cinza", [0.5, 0.5, 0.5]), ("pele", [0.78, 0.58, 0.47]), ("vermelho", [0.7, 0.15, 0.15]),
                    ("verde", [0.2, 0.6, 0.25]), ("azul", [0.15, 0.25, 0.7]), ("quase branco", [0.95, 0.95, 0.95])] {
    let luma = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
    let cb = (rgb[2] - luma) / 1.8556, cr = (rgb[0] - luma) / 1.5748
    let input = buffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 216, 1600)
    CVBufferSetAttachments(input, [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                                   kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                                   kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary, .shouldPropagate)
    CVPixelBufferLockBaseAddress(input, [])
    memset(CVPixelBufferGetBaseAddressOfPlane(input, 0)!, Int32((luma * 255).rounded()),
           CVPixelBufferGetBytesPerRowOfPlane(input, 0) * 1600)
    let chroma = CVPixelBufferGetBaseAddressOfPlane(input, 1)!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<(CVPixelBufferGetBytesPerRowOfPlane(input, 1) * 800) {
        chroma[i] = UInt8((128 + (i % 2 == 0 ? cb : cr) * 255).rounded())
    }
    CVPixelBufferUnlockBaseAddress(input, [])

    let output = buffer(FrameRenderer.pixelFormat, 192, 1080)
    renderer.render(CIImage(cvPixelBuffer: input), crop: CGRect(x: 0, y: 100.3, width: 216, height: 1214),
                    into: output, size: target, mirror: false)
    CVPixelBufferLockBaseAddress(output, .readOnly)
    let yRow = CVPixelBufferGetBytesPerRowOfPlane(output, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
    let y = Double(CVPixelBufferGetBaseAddressOfPlane(output, 0)!.load(fromByteOffset: 540 * yRow + 96, as: UInt8.self))
    let b = Double(CVPixelBufferGetBaseAddressOfPlane(output, 1)!.load(fromByteOffset: 270 * cRow + 96, as: UInt8.self))
    let r = Double(CVPixelBufferGetBaseAddressOfPlane(output, 1)!.load(fromByteOffset: 270 * cRow + 97, as: UInt8.self))
    CVPixelBufferUnlockBaseAddress(output, .readOnly)
    let error = max(abs(y - (16 + 219 * luma)), abs(b - (128 + 224 * cb)), abs(r - (128 + 224 * cr)))
    print("cor \(name): diferença de até \(String(format: "%.1f", error)) em 255")
    if error > 2.5 { fail("Cor: \(name) mudou \(error)") }
}

// Escolha do formato: resolução, depois estabilização, sensor completo e 2× nativo; empate = o primeiro.
func f(_ w: Int, _ h: Int, _ stabilizes: Bool, _ binned: Bool, _ zoom: Bool) -> FormatFacts {
    FormatFacts(width: w, height: h, stabilizes: stabilizes, binned: binned, nativeZoom: zoom)
}
let picks: [(String, Int?, Int?)] = [
    ("estabilização ganha", FormatPicker.best16x9([f(1920, 1080, true, false, true), f(3840, 2160, false, false, true), f(3840, 2160, true, true, false)]), 2),
    ("sensor completo ganha", FormatPicker.best16x9([f(3840, 2160, true, true, true), f(3840, 2160, true, false, false)]), 1),
    ("2× nativo desempata", FormatPicker.best16x9([f(3840, 2160, true, false, false), f(3840, 2160, true, false, true)]), 1),
    ("iguais: o primeiro", FormatPicker.best16x9([f(3840, 2160, true, false, true), f(3840, 2160, true, false, true)]), 0),
    ("4:3 até 4032", FormatPicker.best4x3([f(5712, 4284, true, false, false), f(1920, 1440, true, false, false), f(4032, 3024, true, false, false)]), 2),
    ("sem 4:3", FormatPicker.best4x3([f(3840, 2160, true, false, false)]), nil)
]
for (name, got, expected) in picks where got != expected {
    fail("Formato: \(name): esperado \(String(describing: expected)), obtido \(String(describing: got))")
}

print(failures == 0 ? "Imagem: OK" : "::error::Imagem: \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
