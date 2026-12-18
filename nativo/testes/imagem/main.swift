// Teste de nitidez da faixa com o código de imagem do app (roda no Mac do build, antes do IPA).
// Grava listras finas de contraste conhecido e mede quanto sobra depois do recorte (1,00 = tudo)
// e se a imagem caiu no lugar certo.
import CoreImage
import Foundation

let renderer = FrameRenderer()
let plain = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])   // sem mexer na cor
var failures = 0

func fail(_ text: String) {
    failures += 1
    print("::error::\(text)")
}

/// Listras horizontais com `period` px por ciclo (origem no topo).
func stripes(width: Int, height: Int, period: Double) -> CIImage {
    var data = [Float](repeating: 1, count: width * height * 4)
    for y in 0..<height {
        let v = Float(0.5 + 0.4 * sin(2 * .pi * (Double(y) + 0.5) / period))
        for x in 0..<width { for c in 0..<3 { data[(y * width + x) * 4 + c] = v } }
    }
    return CIImage(bitmapData: data.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
}

/// Contraste que sobrou e erro de posição (px do original) nas linhas de saída.
func measure(_ image: CIImage, size: CGSize, period: Double, crop: CGRect) -> (contrast: Double, shift: Double) {
    let w = Int(size.width), h = Int(size.height)
    var out = [Float](repeating: 0, count: w * h * 4)
    out.withUnsafeMutableBytes {
        plain.render(image, toBitmap: $0.baseAddress!, rowBytes: w * 16,
                     bounds: CGRect(origin: .zero, size: size), format: .RGBAf, colorSpace: nil)
    }
    var s = 0.0, c = 0.0, n = 0.0
    for y in 20..<(h - 20) {
        let source = Double(crop.minY) + (Double(y) + 0.5) * Double(crop.height) / Double(h)
        let a = 2 * .pi * source / period
        let v = Double(out[(y * w + w / 2) * 4]) - 0.5
        s += v * sin(a); c += v * cos(a); n += 1
    }
    s *= 2 / n; c *= 2 / n
    return ((s * s + c * c).squareRoot() / 0.4, atan2(c, s) / (2 * .pi) * period)
}

// Mesma redução da faixa em 4K (2160×1214 → 1920×1080), numa tira estreita.
let target = CGSize(width: 192, height: 1080)
for period in [3.0, 4.0, 6.0] {
    let image = stripes(width: 216, height: 1600, period: period)
    var worst = 1.0, best = 0.0, worstShift = 0.0
    for offset in stride(from: 100.0, to: 102.0, by: 0.17) {     // faixa parando em qualquer fração de pixel
        let crop = CGRect(x: 0, y: offset, width: 216, height: 1214)
        let m = measure(renderer.compose(image, crop: crop, to: target, mirror: false), size: target, period: period, crop: crop)
        worst = min(worst, m.contrast); best = max(best, m.contrast); worstShift = max(worstShift, abs(m.shift))
    }
    print(String(format: "listras de %.0f px: contraste de %.3f a %.3f • erro de posição até %.3f px", period, worst, best, worstShift))
    if worstShift > 0.1 { fail("Imagem: faixa fora do lugar (\(worstShift) px)") }
}
print(failures == 0 ? "Imagem: OK" : "::error::Imagem: \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
