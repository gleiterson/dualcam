import AVFoundation

/// Textos de diagnóstico da câmera para o registro: o que ela oferece e o que está de fato ativo.
enum CameraReport {
    static func name(_ mode: AVCaptureVideoStabilizationMode) -> String {
        if #available(iOS 18.0, *), mode == .cinematicExtendedEnhanced { return "cinemática+ reforçada" }
        switch mode {
        case .off: return "desligada"
        case .standard: return "padrão"
        case .cinematic: return "cinemática"
        case .cinematicExtended: return "cinemática+"
        case .previewOptimized: return "visor"
        case .auto: return "automática"
        default: return "modo \(mode.rawValue)"
        }
    }

    static func modes(of format: AVCaptureDevice.Format) -> [AVCaptureVideoStabilizationMode] {
        var all: [AVCaptureVideoStabilizationMode] = [.standard, .cinematic, .cinematicExtended]
        if #available(iOS 18.0, *) { all.append(.cinematicExtendedEnhanced) }
        return all.filter { format.isVideoStabilizationModeSupported($0) }
    }

    /// Uma linha por formato com 1080 linhas ou mais (os menores não interessam à gravação).
    static func lines(of camera: AVCaptureDevice) -> [String] {
        var seen = Set<String>()
        return camera.formats.compactMap { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard min(d.width, d.height) >= 1080 else { return nil }
            let type = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let kind: String
            switch type {
            case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: kind = "8 bits"
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return nil     // repete o 8 bits
            default: kind = "tipo \(fourCC(type))"
            }
            let fps = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            let stabilization = modes(of: format).map(name).joined(separator: ", ")
            let line = "\(d.width)x\(d.height) \(kind) até \(fps)fps"
                + " • estabilização: \(stabilization.isEmpty ? "nenhuma" : stabilization)"
                + (format.isVideoBinned ? " • sensor agrupado" : "")
                + (format.secondaryNativeResolutionZoomFactors.isEmpty ? "" : " • zoom nativo \(format.secondaryNativeResolutionZoomFactors)")
                + " • campo \(Int(format.videoFieldOfView.rounded()))°"
            return seen.insert(line).inserted ? line : nil
        }
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
