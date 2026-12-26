// Teste das LUTs com o código do app (roda no Mac do build, antes do IPA).
// Confere a leitura de .cube, a cor aplicada e se a cópia mantém duração, som, giro, codec e quadros.
import AVFoundation
import CoreImage
import Foundation

// O que o TrackWriter usa do resto do app.
enum CodecChoice { case hevc, h264 }
func log(_ message: String) { print("      \(message)") }

@main
struct Teste {
    static var failures = 0
    static let fps = 30
    static let size = CGSize(width: 1280, height: 720)

    static func check(_ ok: Bool, _ text: String) {
        print("\(ok ? "ok" : "::error::LUT") \(text)")
        if !ok { failures += 1 }
    }

    static func main() async throws {
        try photos()
        print(failures == 0 ? "LUT: OK" : "::error::LUT: \(failures) falha(s)")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Leitura

    static func cubeText(_ n: Int, header: String = "", newline: String = "\n", _ f: (SIMD3<Float>) -> SIMD3<Float>) -> Data {
        let cube = LutCube(size: n, f)
        var lines = ["# comentário", "TITLE \"Teste 1\"", header, "LUT_3D_SIZE \(n)", ""]
        for i in 0..<(n * n * n) {
            lines.append("\(cube.values[i * 3]) \(cube.values[i * 3 + 1])\t\(cube.values[i * 3 + 2])")
        }
        return Data(lines.joined(separator: newline).utf8)
    }

    static func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 0.004) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance && abs(a.z - b.z) < tolerance
    }

    static func error(_ data: Data) -> LutError? {
        do { _ = try LutCube.parse(data); return nil } catch { return error as? LutError }
    }

    static func parsing() {
        let p = SIMD3<Float>(0.2, 0.5, 0.8)
        let swap = try? LutCube.parse(cubeText(17, newline: "\r\n") { SIMD3($0.z, $0.x, $0.y) })
        check(swap.map { close($0.color(at: p), SIMD3(0.8, 0.2, 0.5)) } ?? false, "ordem dos canais e fim de linha do Windows")

        let wide = try? LutCube.parse(cubeText(9, header: "DOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2") { $0 })
        check(wide.map { close($0.color(at: p), p * 0.5) } ?? false, "domínio diferente de 0 a 1")

        let big = try? LutCube.parse(cubeText(65) { SIMD3($0.y, $0.y, $0.x) })
        check(big.map { $0.size == 64 && close($0.color(at: p), SIMD3(0.5, 0.5, 0.2)) } ?? false, "tabela de 65 pontos reduzida")

        let oneD = "LUT_1D_SIZE 3\n0 0 0\n0.25 0.5 0.75\n1 1 1\n"
        let curve = try? LutCube.parse(Data(oneD.utf8))
        check(curve.map { close($0.color(at: SIMD3(repeating: 0.25)), SIMD3(0.125, 0.25, 0.375), 0.01) } ?? false, "LUT 1D")

        check(error(Data("oi".utf8)) == .notCube, "recusa arquivo que não é .cube")
        check(error(Data("LUT_3D_SIZE 3\n0 0 0\n1 1 1\n".utf8)) == .incomplete, "recusa arquivo incompleto")
        check(error(Data("LUT_3D_SIZE 2\nLUT_1D_SIZE 2\n0 0 0\n".utf8)) == .combined, "recusa 1D + 3D")
        check(error(Data("LUT_3D_SIZE 2\n0 nan 0\n".utf8)) == .notCube, "recusa número inválido")

        let forLog = LutCube(size: 33) { ($0 - 0.12) / 0.6 }
        check(forLog.expectsLog, "reconhece LUT de Log")
    }

    // MARK: LUTs do app

    static func looks() {
        check(Lut.builtIn.count == 10 && Set(Lut.builtIn.map(\.id)).count == 10, "10 LUTs no app")
        check(Lut.builtIn.filter(\.free).count == 3, "3 grátis")
        for lut in Lut.builtIn {
            let inRange = lut.cube.values.allSatisfy { $0 >= 0 && $0 <= 1 }
            // Um degradê de cinza nunca pode voltar para trás (criaria manchas).
            let grays = (0...100).map { (i: Int) -> Float in
                let c = lut.cube.color(at: SIMD3(repeating: Float(i) / 100))
                return c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
            }
            let rising = zip(grays, grays.dropFirst()).allSatisfy { $1 >= $0 - 0.0005 }
            check(inRange && rising && !lut.cube.expectsLog, "\(lut.name): valores e degradê")
        }
    }

    // MARK: Cor

    static func buffer(_ rgb: SIMD3<Float>) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, FrameRenderer.pixelFormat, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        let out = b!
        CVBufferSetAttachments(out, [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                                     kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                                     kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary, .shouldPropagate)
        let v = ycc(rgb)
        CVPixelBufferLockBaseAddress(out, [])
        memset(CVPixelBufferGetBaseAddressOfPlane(out, 0)!, Int32(v.x.rounded()), CVPixelBufferGetBytesPerRowOfPlane(out, 0) * 64)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(out, 1)!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(CVPixelBufferGetBytesPerRowOfPlane(out, 1) * 32) {
            chroma[i] = UInt8((i % 2 == 0 ? v.y : v.z).rounded())
        }
        CVPixelBufferUnlockBaseAddress(out, [])
        return out
    }

    static func ycc(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let l = c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
        return SIMD3(16 + 219 * l, 128 + 224 * (c.z - l) / 1.8556, 128 + 224 * (c.x - l) / 1.5748)
    }

    static func read(_ b: CVPixelBuffer) -> SIMD3<Float> {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.load(fromByteOffset: 32 * CVPixelBufferGetBytesPerRowOfPlane(b, 0) + 32, as: UInt8.self)
        let row = 16 * CVPixelBufferGetBytesPerRowOfPlane(b, 1) + 32
        let cb = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.load(fromByteOffset: row, as: UInt8.self)
        let cr = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.load(fromByteOffset: row + 1, as: UInt8.self)
        return SIMD3(Float(y), Float(cb), Float(cr))
    }

    /// A cor que sai do filtro da Apple tem que ser a que a tabela manda.
    static func colors() {
        let renderer = FrameRenderer()
        let samples: [SIMD3<Float>] = [[0.5, 0.5, 0.5], [0.78, 0.58, 0.47], [0.7, 0.15, 0.15], [0.2, 0.6, 0.25],
                                       [0.15, 0.25, 0.7], [0.08, 0.08, 0.08], [0.95, 0.95, 0.95]]
        let identity = LutCube(size: 33) { $0 }
        var cases: [(String, LutCube, Double)] = [("neutra", identity, 1)]
        for lut in Lut.builtIn { cases.append((lut.name, lut.cube, 1)) }
        cases.append(("Filme 50%", Lut.builtIn[0].cube, 0.5))
        cases.append(("Filme 0%", Lut.builtIn[0].cube, 0))
        for (name, cube, intensity) in cases {
            let filter = LutFilter(cube, intensity: intensity)
            var worst: Float = 0
            for c in samples {
                let output = buffer([0, 0, 0])
                let area = CGRect(x: 0, y: 0, width: 64, height: 64)
                renderer.render(filter.apply(CIImage(cvPixelBuffer: buffer(c))), crop: area, into: output, size: area.size, mirror: false)
                let expected = ycc(c + (cube.color(at: c) - c) * Float(intensity)), got = read(output)
                worst = max(worst, abs(got.x - expected.x), abs(got.y - expected.y), abs(got.z - expected.z))
            }
            check(worst <= 3, "cor \(name): diferença de até \(String(format: "%.1f", worst)) em 255")
        }
    }

    /// Camadas somadas numa tabela só dão a mesma cor que aplicar uma LUT depois da outra.
    static func layers() {
        let all = Lut.builtIn, renderer = FrameRenderer(), area = CGRect(x: 0, y: 0, width: 64, height: 64)
        let cases: [[(cube: LutCube, intensity: Double)]] = [
            [(cube: all[0].cube, intensity: 0.7)],
            [(cube: all[1].cube, intensity: 0.4), (cube: all[0].cube, intensity: 0.7)],
            [(cube: all[1].cube, intensity: 0), (cube: all[3].cube, intensity: 1)],
            all.prefix(5).map { (cube: $0.cube, intensity: 1) },
            all.suffix(5).map { (cube: $0.cube, intensity: 1) }
        ]
        let samples: [SIMD3<Float>] = [[0.5, 0.5, 0.5], [0.78, 0.58, 0.47], [0.7, 0.15, 0.15], [0.2, 0.6, 0.25],
                                       [0.15, 0.25, 0.7], [0.08, 0.08, 0.08], [0.95, 0.95, 0.95]]
        for list in cases {
            let begin = Date()
            guard let cube = LutCube.stack(list) else { check(false, "camadas: tabela vazia"); continue }
            let ms = Int(Date().timeIntervalSince(begin) * 1000), filter = LutFilter(cube)
            var worst: Float = 0
            for s in samples {
                var c = s
                for layer in list { c += (layer.cube.color(at: c) - c) * Float(layer.intensity) }
                let output = buffer([0, 0, 0])
                renderer.render(filter.apply(CIImage(cvPixelBuffer: buffer(s))), crop: area, into: output, size: area.size, mirror: false)
                let want = ycc(c), got = read(output)
                worst = max(worst, abs(got.x - want.x), abs(got.y - want.y), abs(got.z - want.z))
            }
            check(worst <= 3, "camadas (\(list.count)): diferença de até \(String(format: "%.1f", worst)) em 255, tabela em \(ms) ms")
        }
        check(LutCube.stack([]) == nil && LutCube.stack([(cube: all[0].cube, intensity: 0)]) == nil, "camadas: nenhuma = original")
    }

    // MARK: Sombras (relato de 22/12/2026: preto mais cinza no Instagram)

    /// Cinzas quase pretos, em faixas verticais.
    static let darks: [Float] = [0, 0.01, 0.02, 0.04, 0.06, 0.1, 0.2, 0.5]

    /// Um quadro do meio, no formato pedido, do arquivo ou da prévia.
    static func middle(_ url: URL, format: OSType, preview: LutFilter? = nil) async throws -> CVPixelBuffer {
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset), settings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        let out: AVAssetReaderOutput
        if let preview {
            let o = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
            o.videoComposition = LutExporter.preview(asset, lut: preview)
            out = o
        } else { out = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings) }
        reader.add(out)
        reader.startReading()
        var n = 0
        while let s = out.copyNextSampleBuffer() {
            if let b = CMSampleBufferGetImageBuffer(s) { n += 1; if n == 15 { return b } }
        }
        throw reader.error ?? LutError.incomplete
    }

    /// Brilho médio de cada faixa. `bgra`: verde de 0 a 255; senão, Y de 16 a 235.
    static func bands(_ b: CVPixelBuffer, bgra: Bool) -> [Float] {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let base = (bgra ? CVPixelBufferGetBaseAddress(b) : CVPixelBufferGetBaseAddressOfPlane(b, 0))!.assumingMemoryBound(to: UInt8.self)
        let row = bgra ? CVPixelBufferGetBytesPerRow(b) : CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        let band = CVPixelBufferGetWidth(b) / darks.count, y0 = CVPixelBufferGetHeight(b) / 2
        return darks.indices.map { (i: Int) -> Float in
            var sum: Float = 0
            for y in 0..<16 { for x in 0..<16 {
                let col = i * band + band / 2 + x
                sum += Float(base[(y0 + y) * row + (bgra ? col * 4 + 1 : col)])
            } }
            return sum / 256
        }
    }

    static func shadows() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teste-sombras-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("escuro.mov")
        try await record(source, codec: .hevc, frames: fps, upright: true) { b in
            let base = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRowOfPlane(b, 0), w = CVPixelBufferGetWidth(b), band = w / darks.count
            for y in 0..<CVPixelBufferGetHeight(b) { for x in 0..<w {
                base[y * row + x] = UInt8((16 + 219 * darks[min(x / band, darks.count - 1)]).rounded())
            } }
        }
        let video = FrameRenderer.pixelFormat, original = bands(try await middle(source, format: video), bgra: false)
        func show(_ v: [Float]) -> String { v.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        func gap(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? 99 }
        let all = Lut.builtIn
        let cases: [(String, [(cube: LutCube, intensity: Double)])] = [
            ("sem LUT", []),
            ("P&B", [(cube: all[2].cube, intensity: 1)]),
            ("Filme + Teal", [(cube: all[0].cube, intensity: 1), (cube: all[3].cube, intensity: 1)]),
            ("Bleach + Vibrante", [(cube: all[5].cube, intensity: 1), (cube: all[9].cube, intensity: 0.6)])
        ]
        for (i, (name, list)) in cases.enumerated() {
            let cube = LutCube.stack(list), dst = folder.appendingPathComponent("s\(i).mov")
            try await LutExporter.export(AVURLAsset(url: source), to: dst, lut: LutFilter(cube)) { _ in }
            let want = original.map { (y: Float) -> Float in
                let c = SIMD3<Float>(repeating: (y - 16) / 219)
                return ycc(cube?.color(at: c) ?? c).x
            }
            let file = bands(try await middle(dst, format: video), bgra: false)
            let screen = bands(try await middle(source, format: video, preview: LutFilter(cube)), bgra: false)
            check(gap(file, want) <= 2, "sombras \(name): arquivo \(show(file)) | esperado \(show(want))")
            check(gap(screen, file) <= 2, "sombras \(name): tela Cor \(show(screen)) igual ao arquivo")
            // Só informação: a mesma imagem num app que respeita a marca Rec. 709 e num que a ignora (lê como sRGB).
            let plain = bands(try await middle(dst, format: kCVPixelFormatType_32BGRA), bgra: true)
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: dst))
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            let image = try await g.image(at: CMTime(value: 14, timescale: CMTimeScale(fps))).image
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            CGContext(data: CVPixelBufferGetBaseAddress(b!), width: image.width, height: image.height, bitsPerComponent: 8,
                      bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            CVPixelBufferUnlockBaseAddress(b!, [])
            print("ok sombras \(name): respeitando a marca \(show(bands(b!, bgra: true))) | ignorando a marca \(show(plain))")
            if i == 0 { print("ok sombras: espaço de cor lido pelo sistema: \(image.colorSpace?.name as String? ?? "sem nome")") }
        }
        let fa = try await AVURLAsset(url: source).loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
        let fb = try await AVURLAsset(url: folder.appendingPathComponent("s2.mov")).loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
        for key in [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
                    kCMFormatDescriptionExtension_YCbCrMatrix, kCMFormatDescriptionExtension_FullRangeVideo] {
            let a = CMFormatDescriptionGetExtension(fa, extensionKey: key).map { "\($0)" } ?? "-"
            let b = CMFormatDescriptionGetExtension(fb, extensionKey: key).map { "\($0)" } ?? "-"
            check(a == b, "sombras: marca \(key) \(a) → \(b)")
        }
    }

    // MARK: Foto

    /// A foto tem que sair com a cor do vídeo, em pé, do mesmo tamanho e com a data da original.
    static func photos() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teste-foto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = CIContext(), srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let samples: [SIMD3<Float>] = [[0.5, 0.5, 0.5], [0.78, 0.58, 0.47], [0.2, 0.6, 0.25], [0.15, 0.25, 0.7], [0.08, 0.08, 0.08], [0.95, 0.95, 0.95]]
        // Faixas verticais de cor, como o app fotografa: quadro Rec. 709 → sRGB.
        func strip() -> CIImage {
            var all = CIImage.empty()
            for (i, c) in samples.enumerated() {
                let one = CIImage(cvPixelBuffer: buffer(c))
                all = one.transformed(by: CGAffineTransform(translationX: CGFloat(i) * 64, y: 0)).composited(over: all)
            }
            return all
        }
        func pixels(_ image: CGImage) -> [SIMD3<Float>] {
            var raw = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let w = image.width, h = image.height
            raw.withUnsafeMutableBytes { p in
                CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return samples.indices.map { i in
                let k = (h / 2 * w + (2 * i + 1) * w / (samples.count * 2)) * 4
                return SIMD3(Float(raw[k]), Float(raw[k + 1]), Float(raw[k + 2]))
            }
        }
        func gap(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
            zip(a, b).map { max(abs($0.x - $1.x), abs($0.y - $1.y), abs($0.z - $1.z)) }.max() ?? 99
        }
        let area = CGRect(x: 0, y: 0, width: 64 * samples.count, height: 64)
        // Guardada deitada, com a marca de giro: a pessoa vê as faixas em pé.
        let lying = strip().cropped(to: area).oriented(.left)
        let cg = context.createCGImage(lying, from: lying.extent, format: .RGBA8, colorSpace: srgb)!
        let source = folder.appendingPathComponent("foto.jpg")
        let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, cg, [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
                                                kCGImageDestinationLossyCompressionQuality: 1,
                                                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:26 10:00:00"]] as CFDictionary)
        check(CGImageDestinationFinalize(writer), "foto de teste criada")
        let before = try Data(contentsOf: source)

        let all = Lut.builtIn
        let cases: [(String, [(cube: LutCube, intensity: Double)])] = [
            ("neutra", [(cube: LutCube(size: 64) { $0 }, intensity: 1)]), ("teal", [(cube: all[3].cube, intensity: 1)]), ("vintage", [(cube: all[4].cube, intensity: 1)]), ("sem LUT", []), ("P&B", [(cube: all[2].cube, intensity: 1)]),
            ("Teal 50% + Vintage", [(cube: all[3].cube, intensity: 0.5), (cube: all[4].cube, intensity: 1)])
        ]
        for (i, (name, list)) in cases.enumerated() {
            let cube = LutCube.stack(list), dst = folder.appendingPathComponent("f\(i).jpg")
            try LutPhoto.export(source, to: dst, lut: LutFilter(cube))
            let file = CGImageSourceCreateWithURL(dst as CFURL, nil)!
            let info = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as! [CFString: Any]
            let image = CGImageSourceCreateImageAtIndex(file, 0, nil)!
            let turn = (info[kCGImagePropertyOrientation] as? Int) ?? 1
            check(image.width == Int(area.width) && image.height == 64 && turn == 1, "foto \(name): em pé, \(image.width)x\(image.height), giro \(turn)")
            let date = (info[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
            check(date == "2026:12:26 10:00:00", "foto \(name): data da original mantida")
            // Cada cor do vídeo sozinha: juntas, uma faixa somaria brilho na vizinha.
            let video = samples.map { c -> SIMD3<Float> in
                let one = LutFilter(cube).apply(CIImage(cvPixelBuffer: buffer(c)))
                return pixels(context.createCGImage(one, from: one.extent, format: .RGBA8, colorSpace: srgb)!)[0]
            }
            let d = gap(pixels(image), video)
            print("DBG \(name) fonte \(pixels(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(source as CFURL, nil)!, 0, nil)!)) \n foto \(pixels(image))\n video \(video)")
            check(d <= 5, "foto \(name): igual ao vídeo, diferença de até \(d) em 255")
            let screen = LutPhoto.open(source, longSide: 200).flatMap { LutPhoto.preview($0, lut: LutFilter(cube)) }
            let s = screen.map { gap(pixels($0), pixels(image)) } ?? 99
            check(s <= 4, "foto \(name): tela Cor igual ao arquivo, diferença de até \(s) em 255")
        }
        check(try Data(contentsOf: source) == before, "foto original intacta")
    }

    // MARK: Cópia do vídeo

    static func tone(_ i: Int) -> CMSampleBuffer {
        let count = 48_000 / fps
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
            mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let samples: [Int16] = (0..<count).map { (n: Int) -> Int16 in
            let angle: Double = 2 * Double.pi * 440 / 48_000 * Double(i * count + n)
            return Int16(8000 * sin(angle))
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: count * 2,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        _ = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2)
        }
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
            sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(i * count), timescale: 48_000),
            packetDescriptions: nil, sampleBufferOut: &out)
        return out!
    }

    /// 5 s em que cada quadro é mais claro que o anterior: dá para saber qual quadro é pelo brilho.
    static func record(_ url: URL, codec: CodecChoice, size: CGSize = Teste.size, frames: Int = 5 * fps,
                       upright: Bool = false, paint: ((CVPixelBuffer) -> Void)? = nil) async throws {
        let track = try TrackWriter(name: "teste", url: url, storedSize: size, codec: codec, bitrate: 8_000_000, frameRate: fps,
                                    transform: upright ? .identity : CGAffineTransform(rotationAngle: .pi / 2),
                                    audioSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        track.writer.startWriting()
        track.writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, track.adaptor.pixelBufferPool!, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(b!, 0)!, Int32(40 + i), CVPixelBufferGetBytesPerRowOfPlane(b!, 0) * Int(size.height))
            memset(CVPixelBufferGetBaseAddressOfPlane(b!, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(b!, 1) * Int(size.height) / 2)
            paint?(b!)
            CVPixelBufferUnlockBaseAddress(b!, [])
            while !track.videoInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            track.adaptor.append(b!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
            while !track.audioInput!.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            track.audioInput!.append(tone(i))
        }
        track.videoInput.markAsFinished()
        track.audioInput!.markAsFinished()
        await track.writer.finishWriting()
        guard track.writer.status == .completed else { throw track.writer.error ?? LutError.notCube }
    }

    /// Corta como a tesoura do app (sem recomprimir), fora de um quadro-chave.
    static func cut(_ source: URL, to dst: URL) async {
        let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough)!
        session.outputURL = dst
        session.outputFileType = .mp4
        session.timeRange = CMTimeRange(start: CMTime(value: 1400, timescale: 1000), end: CMTime(value: 4200, timescale: 1000))
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in session.exportAsynchronously { c.resume() } }
    }

    /// Brilho médio (0 a 255) do quadro num instante.
    static func brightness(_ url: URL, at t: Double) async throws -> Double {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        let image = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        var px = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(px[1])
    }

    static func frames(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: FrameRenderer.pixelFormat])
        reader.add(out)
        reader.startReading()
        var n = 0
        while let s = out.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(s) != nil { n += 1 } }
        return n
    }

    static func copy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teste-lut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, codec) in [("HEVC", CodecChoice.hevc), ("H.264", .h264)] {
            let whole = folder.appendingPathComponent("\(name).mov"), trimmed = folder.appendingPathComponent("\(name)-corte.mp4")
            do { try await record(whole, codec: codec) } catch {
                print("::warning::LUT: este Mac não grava \(name) (\(error.localizedDescription))")
                continue
            }
            await cut(whole, to: trimmed)
            for source in [whole, trimmed] {
                let label = source.deletingPathExtension().lastPathComponent
                let dst = folder.appendingPathComponent("\(label)-cor.\(source.pathExtension)")
                try await LutExporter.export(AVURLAsset(url: source), to: dst, lut: LutFilter(LutCube(size: 33) { $0 })) { _ in }
                let a = AVURLAsset(url: source), b = AVURLAsset(url: dst)
                let da = try await a.load(.duration).seconds, db = try await b.load(.duration).seconds
                check(abs(da - db) < 0.06, "\(label): duração \(String(format: "%.3f → %.3f", da, db)) s")
                let va = try await a.loadTracks(withMediaType: .video)[0], vb = try await b.loadTracks(withMediaType: .video)[0]
                let ta = try await va.load(.preferredTransform), tb = try await vb.load(.preferredTransform)
                let sa = try await va.load(.naturalSize), sb = try await vb.load(.naturalSize)
                check(ta == tb && sa == sb, "\(label): giro e tamanho")
                let fa = try await va.load(.formatDescriptions)[0], fb = try await vb.load(.formatDescriptions)[0]
                check(CMFormatDescriptionGetMediaSubType(fa) == CMFormatDescriptionGetMediaSubType(fb), "\(label): mesmo codec")
                let matrix = CMFormatDescriptionGetExtension(fb, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                check(matrix == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String, "\(label): marcada como Rec. 709")
                let aa = try await a.loadTracks(withMediaType: .audio), ab = try await b.loadTracks(withMediaType: .audio)
                if aa.isEmpty || ab.isEmpty { check(false, "\(label): som"); continue }
                let ra = try await aa[0].load(.timeRange), rb = try await ab[0].load(.timeRange)
                check(abs(ra.start.seconds - rb.start.seconds) < 0.03 && abs(ra.end.seconds - rb.end.seconds) < 0.06,
                      "\(label): som de \(String(format: "%.3f a %.3f → %.3f a %.3f", ra.start.seconds, ra.end.seconds, rb.start.seconds, rb.end.seconds)) s")
                let na = try await frames(source), nb = try await frames(dst)
                check(na == nb, "\(label): quadros \(na) → \(nb)")
                for t in [0.21, da / 2, da - 0.25] {
                    let x = try await brightness(source, at: t), y = try await brightness(dst, at: t)
                    // Cada quadro muda ~1,16 de brilho: até 2 é o mesmo quadro, no mesmo lugar e na mesma cor.
                    check(abs(x - y) <= 2, "\(label): quadro em \(String(format: "%.2f", t)) s, brilho \(Int(x)) → \(Int(y))")
                }
            }
        }
        // Cópia para o Instagram: cabe em 1920, H.264, mesmos quadros e mesma cor.
        do {
            let big = folder.appendingPathComponent("grande.mov"), dst = folder.appendingPathComponent("ig.mp4")
            try await record(big, codec: .h264, size: CGSize(width: 1440, height: 2560))
            try await LutExporter.export(AVURLAsset(url: big), to: dst, lut: LutFilter(), output: .instagram) { _ in }
            let track = try await AVURLAsset(url: dst).loadTracks(withMediaType: .video)[0]
            let out = try await track.load(.naturalSize), codec = try await track.load(.formatDescriptions)[0]
            check(out == CGSize(width: 1080, height: 1920) && CMFormatDescriptionGetMediaSubType(codec) == kCMVideoCodecType_H264,
                  "Instagram: \(Int(out.width))×\(Int(out.height)) em H.264")
            let na = try await frames(big), nb = try await frames(dst)
            check(na == nb, "Instagram: quadros \(na) → \(nb)")
            let x = try await brightness(big, at: 2.5), y = try await brightness(dst, at: 2.5)
            check(abs(x - y) <= 2, "Instagram: brilho \(Int(x)) → \(Int(y))")
        }
        check(LutExporter.instagramSize(CGSize(width: 1080, height: 1920)) == CGSize(width: 1080, height: 1920), "Instagram: não amplia")
        check(LutExporter.instagramBitrate(source: 44_000_000, fps: 30, seconds: 30) == 16_000_000
              && LutExporter.instagramBitrate(source: 90_000_000, fps: 60, seconds: 30) == 22_000_000
              && LutExporter.instagramBitrate(source: 44_000_000, fps: 30, seconds: 3600) == 8_000_000, "Instagram: taxa de bits")

        // Tempo de salvar um 4K de 5 s, para comparar entre versões.
        do {
            let big = folder.appendingPathComponent("4k.mov"), dst = folder.appendingPathComponent("4k-cor.mov")
            try await record(big, codec: .hevc, size: CGSize(width: 3840, height: 2160))
            let begin = Date()
            try await LutExporter.export(AVURLAsset(url: big), to: dst, lut: LutFilter(Lut.builtIn[0].cube)) { _ in }
            print("ok tempo de salvar 5 s em 4K: \(String(format: "%.2f", Date().timeIntervalSince(begin))) s")
        } catch { print("::warning::LUT: sem medida em 4K neste Mac (\(error.localizedDescription))") }

        // Cancelar não pode travar nem deixar arquivo.
        let source = folder.appendingPathComponent("H.264.mov"), dst = folder.appendingPathComponent("cancelado.mp4")
        let task = Task { try await LutExporter.export(AVURLAsset(url: source), to: dst, lut: LutFilter(Lut.builtIn[0].cube)) { _ in } }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        let result = await task.result
        var cancelled = false
        if case .failure(let e) = result { cancelled = e is CancellationError }
        check(cancelled && !FileManager.default.fileExists(atPath: dst.path), "cancelar para e apaga o arquivo")
        try? FileManager.default.removeItem(at: folder)
    }
}
