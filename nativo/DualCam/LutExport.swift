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

    /// `ahead`: quadros em andamento ao mesmo tempo na placa de vídeo (1 = espera cada um terminar).
    static func export(_ asset: AVAsset, to dst: URL, lut: LutFilter, output: Output = .same, ahead: Int = 3,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let stop = StopFlag()
        do {
            try await withTaskCancellationHandler {
                try await run(asset, to: dst, lut: lut, format: output, ahead: ahead, stop: stop, progress: progress)
            } onCancel: { stop.set() }
        } catch {
            try? FileManager.default.removeItem(at: dst)
            throw error
        }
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

    private static func run(_ asset: AVAsset, to dst: URL, lut: LutFilter, format: Output, ahead: Int, stop: StopFlag,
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
        // Quadros já entregues à placa de vídeo, na ordem. `sample` fica guardado até ela terminar de ler.
        var waiting: [(task: CIRenderTask, output: CVPixelBuffer, time: CMTime, sample: CMSampleBuffer)] = []
        var ended = false
        let videoStep: () -> Bool = {
            while !ended, waiting.count < max(ahead, 1) {
                guard let sample = videoOut.copyNextSampleBuffer() else { ended = true; break }
                guard let source = CMSampleBufferGetImageBuffer(sample) else { continue }
                guard let pool = adaptor.pixelBufferPool else { stop.set(); return false }
                var output: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
                guard let output, let task = try? renderer.start(lut.apply(CIImage(cvPixelBuffer: source)), crop: frame,
                                                                 into: output, size: target) else { stop.set(); return false }
                waiting.append((task, output, CMSampleBufferGetPresentationTimeStamp(sample), sample))
            }
            guard !waiting.isEmpty else { return false }
            let (task, output, time, _) = waiting.removeFirst()
            guard (try? task.waitUntilCompleted()) != nil else { stop.set(); return false }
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
