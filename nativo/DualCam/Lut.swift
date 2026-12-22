import CoreImage
import CoreVideo
import Foundation

/// Tabela de cor 3D: para cada cor de entrada (Rec. 709, 0 a 1), a cor de saída. O vermelho anda primeiro.
struct LutCube: Codable, Equatable {
    static let builtInSize = 33
    /// Acima disso a tabela é reduzida: não muda a imagem e nem todo iPhone aceita maior.
    static let maxSize = 64

    let size: Int
    /// R, G, B de cada ponto, em sequência.
    let values: [Float]

    init(size: Int, values: [Float]) {
        self.size = size
        self.values = values
    }

    /// Monta a tabela calculando cada ponto.
    init(size: Int, _ color: (SIMD3<Float>) -> SIMD3<Float>) {
        var out: [Float] = []
        out.reserveCapacity(size * size * size * 3)
        let step = 1 / Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let c = color(SIMD3(Float(r) * step, Float(g) * step, Float(b) * step))
                    out.append(c.x); out.append(c.y); out.append(c.z)
                }
            }
        }
        self.size = size
        values = out
    }

    /// Cor de saída, interpolando entre os 8 pontos vizinhos.
    func color(at p: SIMD3<Float>) -> SIMD3<Float> {
        let top = Float(size - 1)
        let q = clamp01(p) * top
        let low = SIMD3<Float>(q.x.rounded(.down), q.y.rounded(.down), q.z.rounded(.down))
        let f = q - low
        let r = Int(low.x), g = Int(low.y), b = Int(low.z)
        var sum = SIMD3<Float>(repeating: 0)
        for i in 0..<8 {
            let dr = i & 1, dg = (i >> 1) & 1, db = (i >> 2) & 1
            let wr = dr == 1 ? f.x : 1 - f.x
            let wg = dg == 1 ? f.y : 1 - f.y
            let wb = db == 1 ? f.z : 1 - f.z
            let w = wr * wg * wb
            if w == 0 { continue }
            let k = (((b + db) * size + g + dg) * size + r + dr) * 3
            sum += SIMD3(values[k], values[k + 1], values[k + 2]) * w
        }
        return sum
    }

    /// Várias LUTs, uma por cima da outra, numa tabela só: aplicar cinco custa o mesmo que aplicar uma.
    static func stack(_ layers: [(cube: LutCube, intensity: Double)]) -> LutCube? {
        let used = layers.filter { $0.intensity > 0 }
        guard let first = used.first else { return nil }
        return LutCube(size: used.count == 1 ? first.cube.size : maxSize) { source in
            var c = source
            for layer in used {
                let look = layer.cube.color(at: c)
                c = clamp01(c + (look - c) * Float(min(layer.intensity, 1)))
            }
            return c
        }
    }

    /// Formato do Core Image (RGBA), já misturado com o original: 0 = original, 1 = LUT inteira.
    func filterData(intensity: Float) -> Data {
        var out = [Float](repeating: 1, count: size * size * size * 4)
        let step = 1 / Float(size - 1)
        var i = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let source = SIMD3(Float(r) * step, Float(g) * step, Float(b) * step)
                    let look = SIMD3(values[i * 3], values[i * 3 + 1], values[i * 3 + 2])
                    let c = clamp01(source + (look - source) * intensity)
                    out[i * 4] = c.x; out[i * 4 + 1] = c.y; out[i * 4 + 2] = c.z
                    i += 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    /// LUTs de Log jogam no preto tudo abaixo do "preto" do Log (perto de 0,09). Num vídeo normal isso
    /// apaga as sombras.
    var expectsLog: Bool {
        func gray(_ v: Float) -> Float {
            let c = color(at: SIMD3(repeating: v))
            return (c.x + c.y + c.z) / 3
        }
        return gray(0.09) <= 0.02 && gray(0.45) > 0.2
    }
}

private func clamp01(_ v: SIMD3<Float>) -> SIMD3<Float> {
    v.clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
}

// MARK: - Arquivo .cube

enum LutError: LocalizedError, Equatable {
    case notCube, combined, badSize, incomplete

    var errorDescription: String? {
        switch self {
        case .notCube: return "não é um arquivo .cube válido"
        case .combined: return "tem duas tabelas (1D + 3D), formato não aceito"
        case .badSize: return "tamanho de tabela não aceito"
        case .incomplete: return "arquivo incompleto"
        }
    }
}

extension LutCube {
    /// Lê um .cube 3D ou 1D.
    static func parse(_ data: Data) throws -> LutCube {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw LutError.notCube
        }
        var size3D: Int?, size1D: Int?
        var low = SIMD3<Float>(repeating: 0), high = SIMD3<Float>(repeating: 1)
        var table: [Float] = []

        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first, !first.hasPrefix("#") else { continue }
            if let r = Float(first) {
                guard parts.count >= 3, let g = Float(parts[1]), let b = Float(parts[2]),
                      r.isFinite, g.isFinite, b.isFinite else { throw LutError.notCube }
                table.append(r); table.append(g); table.append(b)
                continue
            }
            let numbers = parts.dropFirst().compactMap { Float($0) }
            switch first.uppercased() {
            case "LUT_3D_SIZE": size3D = parts.count > 1 ? Int(parts[1]) : nil
            case "LUT_1D_SIZE": size1D = parts.count > 1 ? Int(parts[1]) : nil
            case "DOMAIN_MIN" where numbers.count >= 3: low = SIMD3(numbers[0], numbers[1], numbers[2])
            case "DOMAIN_MAX" where numbers.count >= 3: high = SIMD3(numbers[0], numbers[1], numbers[2])
            case "LUT_3D_INPUT_RANGE" where numbers.count >= 2, "LUT_1D_INPUT_RANGE" where numbers.count >= 2:
                low = SIMD3(repeating: numbers[0]); high = SIMD3(repeating: numbers[1])
            default: break      // TITLE e campos próprios de cada programa
            }
        }

        if size3D != nil, size1D != nil { throw LutError.combined }
        let span = high - low
        guard span.x > 0, span.y > 0, span.z > 0 else { throw LutError.notCube }

        if let n = size1D {
            guard (2...65_536).contains(n) else { throw LutError.badSize }
            guard table.count == n * 3 else { throw LutError.incomplete }
            func curve(_ v: Float, _ channel: Int) -> Float {
                let x = min(max(v, 0), 1) * Float(n - 1)
                let i = min(Int(x), n - 2)
                let f = x - Float(i)
                return table[i * 3 + channel] * (1 - f) + table[(i + 1) * 3 + channel] * f
            }
            return LutCube(size: maxSize) { c in
                let p = (c - low) / span
                return SIMD3(curve(p.x, 0), curve(p.y, 1), curve(p.z, 2))
            }
        }

        guard let n = size3D else { throw LutError.notCube }
        guard (2...256).contains(n) else { throw LutError.badSize }
        guard table.count == n * n * n * 3 else { throw LutError.incomplete }
        let cube = LutCube(size: n, values: table)
        let plain = low == SIMD3(repeating: 0) && high == SIMD3(repeating: 1)
        if plain, n <= maxSize { return cube }
        return LutCube(size: min(max(n, builtInSize), maxSize)) { cube.color(at: ($0 - low) / span) }
    }
}

// MARK: - LUTs do app

/// Receita de uma LUT do app. É calculada na hora: não ocupa espaço no app.
struct LutLook {
    var contrast: Float = 0
    var saturation: Float = 1
    /// Positivo esquenta, negativo esfria.
    var warmth: Float = 0
    var shadows = SIMD3<Float>(0, 0, 0)
    var highlights = SIMD3<Float>(0, 0, 0)
    var black = SIMD3<Float>(0, 0, 0)
    var white = SIMD3<Float>(1, 1, 1)

    private static func luma(_ c: SIMD3<Float>) -> Float { c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722 }

    func color(_ input: SIMD3<Float>) -> SIMD3<Float> {
        let before = Self.luma(input)
        // Temperatura, sem mudar o brilho.
        var c = input * SIMD3(1 + warmth, 1, 1 - warmth)
        c = clamp01(c * (before / max(Self.luma(c), 0.000001)))
        // Contraste em S em torno do meio-tom; preto e branco ficam no lugar.
        let bend: SIMD3<Float> = c * (1 - c) * (c - 0.45)
        c += bend * (4 * contrast)
        let gray = Self.luma(c)
        c = SIMD3(repeating: gray) + (c - gray) * saturation
        // Cor nas sombras e nas luzes, sem tingir o preto e o branco puros.
        let l = min(max(gray, 0), 1)
        let inShadows: Float = 6.8 * l * (1 - l) * (1 - l)
        let inHighlights: Float = 6.75 * l * l * (1 - l)
        c += shadows * inShadows
        c += highlights * inHighlights
        return clamp01(black + (white - black) * clamp01(c))
    }
}

struct Lut: Identifiable {
    let id: String
    let name: String
    let cube: LutCube
    var free = false
    var imported = false
    var expectsLog = false

    static let builtIn: [Lut] = [
        make("filme", "Filme", free: true,
             LutLook(contrast: 0.28, saturation: 0.92, warmth: 0.02, shadows: [-0.015, 0.012, 0.02],
                     highlights: [0.02, 0.008, -0.025], black: [0.03, 0.03, 0.035], white: [0.97, 0.965, 0.94])),
        make("quente", "Quente", free: true,
             LutLook(contrast: 0.12, saturation: 1.05, warmth: 0.07, shadows: [0.01, 0, -0.01],
                     highlights: [0.02, 0.008, -0.02], white: [1, 1, 0.98])),
        make("pb", "P&B", free: true,
             LutLook(contrast: 0.35, saturation: 0, black: [0.015, 0.015, 0.015], white: [0.985, 0.985, 0.985])),
        make("teal", "Teal & Orange",
             LutLook(contrast: 0.25, saturation: 1.08, warmth: 0.03, shadows: [-0.07, 0.018, 0.05],
                     highlights: [0.045, 0.008, -0.05], black: [0, 0.005, 0.012], white: [1, 0.99, 0.97])),
        make("vintage", "Vintage",
             LutLook(contrast: -0.10, saturation: 0.78, warmth: 0.05, shadows: [0.02, 0.005, 0.02],
                     highlights: [0.02, 0.01, -0.04], black: [0.085, 0.07, 0.075], white: [0.96, 0.94, 0.87])),
        make("bleach", "Bleach Bypass",
             LutLook(contrast: 0.48, saturation: 0.42, warmth: -0.01, shadows: [-0.005, 0, 0.008])),
        make("moody", "Moody",
             LutLook(contrast: 0.30, saturation: 0.72, warmth: -0.02, shadows: [-0.025, 0.01, 0.02],
                     highlights: [0.015, 0.003, -0.02], black: [0.03, 0.036, 0.04], white: [0.90, 0.89, 0.86])),
        make("frio", "Frio",
             LutLook(contrast: 0.12, saturation: 0.95, warmth: -0.07, shadows: [-0.015, 0, 0.02],
                     highlights: [-0.01, 0.003, 0.015], black: [0, 0.003, 0.01], white: [0.985, 1, 1])),
        make("pele", "Pele natural",
             LutLook(contrast: -0.06, saturation: 0.94, warmth: 0.025, shadows: [0.008, 0, -0.004],
                     highlights: [0.012, 0.004, -0.006], black: [0.012, 0.01, 0.01], white: [1, 0.995, 0.985])),
        make("vibrante", "Vibrante",
             LutLook(contrast: 0.18, saturation: 1.2, warmth: 0.01, shadows: [0, 0, 0.005], highlights: [0.005, 0.002, 0]))
    ]

    private static func make(_ id: String, _ name: String, free: Bool = false, _ look: LutLook) -> Lut {
        Lut(id: id, name: name, cube: LutCube(size: LutCube.builtInSize, look.color), free: free)
    }
}

// MARK: - Aplicar na imagem

/// Aplica a LUT com o filtro da Apple. A prévia e a exportação usam este mesmo código.
final class LutFilter: @unchecked Sendable {
    /// As LUTs trabalham no sinal Rec. 709, o mesmo que o app grava (veja FrameRenderer).
    static let colorSpace: CGColorSpace = {
        let tags: [CFString: CFString] = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        return CVImageBufferCreateColorSpaceFromAttachments(tags as CFDictionary)?.takeRetainedValue()
            ?? CGColorSpace(name: CGColorSpace.itur_709)!
    }()

    private let lock = NSLock()
    private var filter: CIFilter?

    init(_ cube: LutCube? = nil, intensity: Double = 1) { set(cube, intensity: intensity) }

    /// nil = imagem original.
    func set(_ cube: LutCube?, intensity: Double) {
        var new: CIFilter?
        if let cube, intensity > 0 {
            new = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": cube.size,
                "inputCubeData": cube.filterData(intensity: Float(min(intensity, 1))),
                "inputColorSpace": Self.colorSpace
            ])
        }
        lock.lock(); filter = new; lock.unlock()
    }

    /// Passa a usar a cor de outro filtro, já calculada.
    func take(_ other: LutFilter) {
        other.lock.lock(); let new = other.filter; other.filter = nil; other.lock.unlock()
        lock.lock(); filter = new; lock.unlock()
    }

    func apply(_ image: CIImage) -> CIImage {
        lock.lock(); defer { lock.unlock() }
        guard let filter else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        let out = filter.outputImage ?? image
        filter.setValue(nil, forKey: kCIInputImageKey)      // não segura o quadro
        return out
    }
}
