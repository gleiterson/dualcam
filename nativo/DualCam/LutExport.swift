import AVFoundation
import CoreImage

/// Cria uma cópia do vídeo com a LUT aplicada: mesmo tamanho, codec e quadros; o som é copiado sem recomprimir.
/// O original não é alterado.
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

    static func export(_ asset: AVAsset, to dst: URL, lut: LutFilter,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let stop = StopFlag()
        do {
            try await withTaskCancellationHandler {
                try await run(asset, to: dst, lut: lut, stop: stop, progress: progress)
            } onCancel: { stop.set() }
        } catch {
            try? FileManager.default.removeItem(at: dst)
            throw error
        }
    }

    private static func run(_ asset: AVAsset, to dst: URL, lut: LutFilter, stop: StopFlag,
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
        writer.shouldOptimizeForNetworkUse = true
        let h264 = formats.first.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 } ?? false
        let frameRate = max(Int(fps.rounded()), 1)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate(source: Double(rate)),
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate
        ]
        if h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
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
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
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
            renderer.render(lut.apply(CIImage(cvPixelBuffer: source)), crop: frame, into: output, size: size, mirror: false)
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
