import AVFoundation

/// Um arquivo de saída (vídeo + áudio). O app usa dois: o 9:16 e o 16:9.
/// Grava sempre MOV em blocos: se o app fechar no meio, o que já foi gravado continua abrindo
/// (TakeFiles troca para MP4 no fim, sem recomprimir).
final class TrackWriter {
    let name: String
    let url: URL
    let storedSize: CGSize
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput?
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    var appendedFrames = 0
    var droppedFrames = 0

    init(name: String,
         url: URL,
         storedSize: CGSize,
         codec: CodecChoice,
         bitrate: Int,
         frameRate: Int,
         transform: CGAffineTransform,
         audioSettings: [String: Any]?) throws {
        self.name = name
        self.url = url
        self.storedSize = storedSize

        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // No pior caso, perdem-se os últimos ~2 s.
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(storedSize.width),
            AVVideoHeightKey: Int(storedSize.height),
            AVVideoCompressionPropertiesKey: compression,
            // Diz ao player qual é a cor (Rec. 709): sem isso, cada app adivinha.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]

        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = transform
        guard writer.canAdd(videoInput) else {
            throw NSError(domain: "FlowTake", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(name): não foi possível adicionar a trilha de vídeo"])
        }
        writer.add(videoInput)

        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: FrameRenderer.pixelFormat,
                kCVPixelBufferWidthKey as String: Int(storedSize.width),
                kCVPixelBufferHeightKey as String: Int(storedSize.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ])

        if let audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioInput = nil
                log("\(name): não foi possível adicionar a trilha de áudio (seguindo sem áudio)")
            }
        } else {
            audioInput = nil
        }
    }
}
