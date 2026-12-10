import Foundation
import Combine
import AVFoundation

// MARK: - Opções

enum SensorMode: String, CaseIterable, Identifiable, Codable {
    case uhd16x9 = "4K 16:9"
    case full4x3 = "4:3 (sensor inteiro)"
    var id: String { rawValue }
}

enum OutputResolution: String, CaseIterable, Identifiable, Codable {
    case p1080 = "1080p"
    case p4k = "4K"
    var id: String { rawValue }

    /// Lado maior do arquivo final.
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

enum BandStart: String, CaseIterable, Identifiable, Codable {
    case top = "Topo"
    case center = "Centro"
    case bottom = "Base"
    var id: String { rawValue }

    var pan: CGFloat {
        switch self {
        case .top: return 0
        case .center: return 0.5
        case .bottom: return 1
        }
    }
}

// MARK: - Ajustes salvos

struct CaptureSettings: Codable, Equatable {
    var mode: CaptureMode = .dual
    var sensor: SensorMode = .uhd16x9
    var resolution: OutputResolution = .p1080
    var fps: Int = 30
    var codec: CodecChoice = .hevc
    var stabilization: StabilizationChoice = .standard
    var bandStart: BandStart = .center
    var microphone: Bool = true
    var saveToPhotos: Bool = true
    var keepInApp: Bool = true
    var grid: Bool = true
    var level: Bool = true
    var zebra: Bool = false
    var histogram: Bool = false

    /// Taxa de bits de um arquivo (bits/s), proporcional a resolução e fps.
    var bitrate: Int {
        let base: Double = codec == .hevc ? 11_000_000 : 16_000_000   // 1080p30
        let pixels = Double(resolution.longSide * resolution.shortSide) / (1920.0 * 1080.0)
        let fpsFactor = Double(fps) / 30.0
        return Int(min(base * pixels * fpsFactor, 100_000_000))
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
