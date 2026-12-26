import AVFoundation
import CoreImage
import VideoToolbox

/// Cria outro arquivo do vídeo com a LUT aplicada e os mesmos quadros; o som é copiado sem recomprimir.
/// O arquivo de origem não é alterado.
enum LutExporter {
    enum Failure: LocalizedError {
        case noVideo, setup, stopped(String)
        var errorDescription: String? {
            switch self {
            case .noVideo: return "o arquivo não tem imagem"
            case .setup: return "não deu para preparar a cópia"
            case .stopped(let why): return why
            }
        }
    }

    /// A cópia passa por uma segunda compressão: 30% mais bits que o original para a perda não aparecer.
    static func bitrate(source: Double) -> Int { Int(min(max(source * 1.3, 8_000_000), 200_000_000)) }

    /// Como sai o arquivo.
    enum Output {
        /// Mesmo tamanho e codec do vídeo.
        case same
        /// Dentro dos limites que a Meta documenta para Reels (dez/2026): até 1920 px e 25 Mbps, em H.264.
        case instagram
    }

    /// Reduz (nunca amplia) para o lado maior caber em 1920.
    static func instagramSize(_ size: CGSize) -> CGSize {
        let k = min(1, 1920 / max(size.width, size.height, 1))
        return CGSize(width: (size.width * k / 2).rounded() * 2, height: (size.height * k / 2).rounded() * 2)
    }

    /// 16 Mbps a 30 fps e 22 Mbps a 60, menos se o vídeo já é mais leve. Vídeos longos baixam até 8 Mbps
    /// para tentar caber nos 300 MB.
    static func instagramBitrate(source: Double, fps: Double, seconds: Double) -> Int {
        let wanted = min(fps > 40 ? 22_000_000 : 16_000_000, max(source * 1.3, 8_000_000))
        return Int(max(min(wanted, 280_000_000 * 8 / max(seconds, 1)), 8_000_000))
    }

    static func export(_ asset: AVAsset, to dst: URL, lut: LutFilter, output: Output = .same,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let stop = StopFlag()
        do {
            try await withTaskCancellationHandler {
                try await run(asset, to: dst, lut: lut, format: output, stop: stop, progress: progress)
            } onCancel: { stop.set() }
        } catch {
            try? FileManager.default.removeItem(at: dst)
            throw error
        }
    }

    /// O vídeo com a LUT na tela, sem criar arquivo. Fica aqui para o teste comparar com o arquivo salvo.
    static func preview(_ source: AVAsset, lut: LutFilter) -> AVVideoComposition {
        let context = CIContext(options: [.cacheIntermediates: false])
        let c = AVMutableVideoComposition(asset: source) { request in
            request.finish(with: lut.apply(request.sourceImage), context: context)
        }
        c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return c
    }

    /// O arquivo novo existe duas vezes por um instante (no app e no Fotos ou no app que recebe).
    static func checkSpace(for source: AVAsset, output: Output) async throws {
        guard let track = try await source.loadTracks(withMediaType: .video).first else { return }
        let (rate, fps) = try await track.load(.estimatedDataRate, .nominalFrameRate)
        let seconds = CMTimeGetSeconds(try await source.load(.duration))
        let bits = output == .instagram ? instagramBitrate(source: Double(rate), fps: Double(fps), seconds: seconds)
            : bitrate(source: Double(rate))
        let needed = Int64(Double(bits) / 8 * seconds * 2 + 200_000_000)
        let free = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        if let free, free < needed {
            let text = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            throw Failure.stopped("falta espaço no iPhone (precisa de \(text) livres)")
        }
    }

    private static func run(_ asset: AVAsset, to dst: URL, lut: LutFilter, format: Output, stop: StopFlag,
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let (size, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .estimatedDataRate)
        let (fps, formats) = try await track.load(.nominalFrameRate, .formatDescriptions)
        let duration = max(CMTimeGetSeconds(try await asset.load(.duration)), 0.01)
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let audioFormat = try await audioTrack?.load(.formatDescriptions).first

        // Leitura
        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: FrameRenderer.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw Failure.setup }
        reader.add(videoOut)
        var audioOut: AVAssetReaderTrackOutput?
        if let audioTrack {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            guard reader.canAdd(out) else { throw Failure.setup }
            reader.add(out)
            audioOut = out
        }

        // Escrita
        try? FileManager.default.removeItem(at: dst)
        let writer = try AVAssetWriter(outputURL: dst, fileType: dst.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        let forInstagram = format == .instagram
        // Reescreve o arquivo inteiro no fim: só vale para o que vai direto para a internet.
        writer.shouldOptimizeForNetworkUse = forInstagram
        let target = forInstagram ? instagramSize(size) : size
        let h264 = forInstagram || formats.first.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 } ?? false
        let frameRate = max(Int(fps.rounded()), 1)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: forInstagram
                ? instagramBitrate(source: Double(rate), fps: Double(fps), seconds: duration) : bitrate(source: Double(rate)),
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate
        ]
        if forInstagram { compression[kVTCompressionPropertyKey_DataRateLimits as String] = [25_000_000 / 8, 1] }     // bytes por segundo
        if h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(target.width),
            AVVideoHeightKey: Int(target.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: FrameRenderer.pixelFormat,
            kCVPixelBufferWidthKey as String: Int(target.width),
            kCVPixelBufferHeightKey as String: Int(target.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        guard writer.canAdd(videoIn) else { throw Failure.setup }
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw Failure.setup }
            writer.add(input)
            audioIn = input
        }

        guard reader.startReading() else { throw reader.error ?? Failure.setup }
        guard writer.startWriting() else { throw writer.error ?? Failure.setup }
        writer.startSession(atSourceTime: .zero)

        // Imagem e som andam em filas separadas: o gravador intercala os dois e segura quem se adianta.
        let renderer = FrameRenderer()
        let frame = CGRect(origin: .zero, size: size)
        var lastReport = 0.0
        let videoStep: () -> Bool = {
            guard let sample = videoOut.copyNextSampleBuffer() else { return false }
            guard let source = CMSampleBufferGetImageBuffer(sample) else { return true }
            guard let pool = adaptor.pixelBufferPool else { return false }
            var output: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
            guard let output else { stop.set(); return false }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            // Um quadro por vez: adiantar quadros não ganhou tempo e trocou quadro de lugar (teste de 21/12/2026).
            renderer.render(lut.apply(CIImage(cvPixelBuffer: source)), crop: frame, into: output, size: target, mirror: false)
            guard adaptor.append(output, withPresentationTime: time) else { return false }
            let done = min(CMTimeGetSeconds(time) / duration, 1)
            if done - lastReport >= 0.01 { lastReport = done; progress(done) }
            return true
        }
        async let video: Void = pump(videoIn, writer: writer, stop: stop, next: videoStep)
        if let audioIn, let audioOut {
            let audioStep: () -> Bool = {
                guard let sample = audioOut.copyNextSampleBuffer() else { return false }
                return CMSampleBufferGetNumSamples(sample) == 0 || audioIn.append(sample)
            }
            async let audio: Void = pump(audioIn, writer: writer, stop: stop, next: audioStep)
            _ = await (video, audio)
        } else {
            await video
        }

        if stop.isSet || reader.status != .completed || writer.status != .writing {
            let reason = reader.error ?? writer.error
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try Task.checkCancellation()
            throw reason ?? Failure.stopped("a cópia parou no meio")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.stopped("não deu para fechar o arquivo") }
        progress(1)
    }

    /// Entrega amostras enquanto `next` devolver true. Espera checando o gravador: se ele falhar, sai em vez de travar.
    private static func pump(_ input: AVAssetWriterInput, writer: AVAssetWriter, stop: StopFlag,
                             next: @escaping () -> Bool) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue(label: "flowtake.cor", qos: .userInitiated).async {
                var more = true
                while more, !stop.isSet, writer.status == .writing {
                    if input.isReadyForMoreMediaData {
                        more = autoreleasepool { next() }
                    } else {
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                }
                if writer.status == .writing { input.markAsFinished() }
                done.resume()
            }
        }
    }
}

private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// A cor nas fotos, com o mesmo filtro dos vídeos. O arquivo de origem não é alterado.
enum LutPhoto {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A foto já em pé. `longSide` reduz para a prévia.
    static func open(_ url: URL, longSide: CGFloat? = nil) -> CIImage? {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        guard let longSide else { return image }
        let k = longSide / max(image.extent.width, image.extent.height, 1)
        guard k < 1 else { return image }
        let small = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
        // Desenha uma vez: arrastar a intensidade não reabre nem reduz a foto grande.
        guard let cg = context.createCGImage(small, from: small.extent.integral.insetBy(dx: 1, dy: 1), format: .RGBA8, colorSpace: space(of: image)) else { return nil }
        return CIImage(cgImage: cg)
    }

    /// A foto com a cor, para a tela.
    static func preview(_ image: CIImage, lut: LutFilter) -> CGImage? {
        context.createCGImage(lut.apply(image), from: image.extent, format: .RGBA8, colorSpace: space(of: image))
    }

    /// Cria o JPEG com a cor, no tamanho da foto e com os mesmos dados (data, câmera).
    static func export(_ source: URL, to dst: URL, lut: LutFilter) throws {
        guard let image = open(source) else { throw LutExporter.Failure.stopped("a foto não abriu") }
        var info = image.properties
        // A imagem já sai em pé: sem isto, ela giraria de novo.
        info[kCGImagePropertyOrientation as String] = 1
        if var tiff = info[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            info[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        try context.writeJPEGRepresentation(of: lut.apply(image).settingProperties(info), to: dst,
                                            colorSpace: space(of: image), options: [quality: 0.95])
    }

    private static func space(of image: CIImage) -> CGColorSpace {
        if let s = image.colorSpace, s.model == .rgb, s.supportsOutput { return s }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}
