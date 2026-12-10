import Foundation
import Combine
import AVFoundation
import CoreGraphics

// MARK: - Opções

/// Formato do sensor. O valor bruto fica salvo nos ajustes: não mudar.
enum SensorMode: String, CaseIterable, Identifiable, Codable {
    case uhd16x9 = "4K 16:9"
    case full4x3 = "4:3 (sensor inteiro)"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .uhd16x9: return "Normal"
        case .full4x3: return "Mais nítido (4:3)"
        }
    }
}

enum OutputResolution: String, CaseIterable, Identifiable, Codable {
    case p1080 = "1080p"
    case p4k = "4K"
    var id: String { rawValue }

    var longSide: Int { self == .p4k ? 3840 : 1920 }
    var shortSide: Int { self == .p4k ? 2160 : 1080 }
}

enum CodecChoice: String, CaseIterable, Identifiable, Codable {
    case hevc = "HEVC"
    case h264 = "H.264"
    var id: String { rawValue }
}

enum StabilizationChoice: String, CaseIterable, Identifiable, Codable {
    case off = "Desligada"
    case standard = "Padrão"
    case cinematic = "Cinemática"
    var id: String { rawValue }

    var avMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        }
    }
}

enum CaptureMode: String, CaseIterable, Identifiable, Codable {
    case vertical = "SÓ 9:16"
    case dual = "DUAL"
    case horizontal = "SÓ 16:9"
    case photo = "FOTO"
    var id: String { rawValue }

    var recordsVertical: Bool { self != .horizontal }
    var recordsHorizontal: Bool { self != .vertical }
}

// MARK: - Ajustes salvos

struct CaptureSettings: Codable, Equatable {
    var mode: CaptureMode = .dual
    var sensor: SensorMode = .uhd16x9
    var resolution: OutputResolution = .p4k
    var fps: Int = 30
    var codec: CodecChoice = .hevc
    var stabilization: StabilizationChoice = .standard
    var microphone = true
    var grid = true
    var level = true
    var zebra = false
    var histogram = false
    var showReview = false
    var mirrorFront = false
    var manualLens = false
    var lastPan: Double = 0.5

    init() {}

    /// Lê os ajustes salvos tolerando campos novos ou removidos entre versões.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptureSettings()
        mode = (try? c.decodeIfPresent(CaptureMode.self, forKey: .mode)) ?? d.mode
        sensor = (try? c.decodeIfPresent(SensorMode.self, forKey: .sensor)) ?? d.sensor
        resolution = (try? c.decodeIfPresent(OutputResolution.self, forKey: .resolution)) ?? d.resolution
        fps = (try? c.decodeIfPresent(Int.self, forKey: .fps)) ?? d.fps
        codec = (try? c.decodeIfPresent(CodecChoice.self, forKey: .codec)) ?? d.codec
        stabilization = (try? c.decodeIfPresent(StabilizationChoice.self, forKey: .stabilization)) ?? d.stabilization
        microphone = (try? c.decodeIfPresent(Bool.self, forKey: .microphone)) ?? d.microphone
        grid = (try? c.decodeIfPresent(Bool.self, forKey: .grid)) ?? d.grid
        level = (try? c.decodeIfPresent(Bool.self, forKey: .level)) ?? d.level
        zebra = (try? c.decodeIfPresent(Bool.self, forKey: .zebra)) ?? d.zebra
        histogram = (try? c.decodeIfPresent(Bool.self, forKey: .histogram)) ?? d.histogram
        showReview = (try? c.decodeIfPresent(Bool.self, forKey: .showReview)) ?? d.showReview
        mirrorFront = (try? c.decodeIfPresent(Bool.self, forKey: .mirrorFront)) ?? d.mirrorFront
        manualLens = (try? c.decodeIfPresent(Bool.self, forKey: .manualLens)) ?? d.manualLens
        lastPan = (try? c.decodeIfPresent(Double.self, forKey: .lastPan)) ?? d.lastPan
    }

    /// Taxa de bits (bits/s) para um arquivo com este tamanho gravado.
    func bitrate(for size: CGSize) -> Int {
        let base: Double = codec == .hevc ? 11_000_000 : 16_000_000   // 1080p30
        let pixels = Double(size.width * size.height) / (1920.0 * 1080.0)
        let fpsFactor = Double(fps) / 30.0
        return Int(min(max(base * pixels * fpsFactor, 4_000_000), 100_000_000))
    }

    var summary: String {
        "\(resolution.rawValue) | \(fps) | \(codec.rawValue)"
    }
}

final class SettingsStore: ObservableObject {
    static let key = "dualcam.settings.v2"

    @Published var value: CaptureSettings {
        didSet {
            guard value != oldValue else { return }
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(CaptureSettings.self, from: data) {
            value = saved
        } else {
            value = CaptureSettings()
        }
    }
}
