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
        case .full4x3: return "Sensor inteiro"
        }
    }

    var note: String {
        switch self {
        case .uhd16x9: return "Formato 4K da câmera."
        case .full4x3: return "Faixa mais nítida e com mais cena nos lados. O celular pode esquentar mais."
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

    /// Como o iPhone chama: mais claro que a sigla.
    var label: String {
        switch self {
        case .hevc: return "Alta eficiência (HEVC)"
        case .h264: return "Mais compatível (H.264)"
        }
    }
    var id: String { rawValue }
}

enum StabilizationChoice: String, CaseIterable, Identifiable, Codable {
    case off = "Desligada"
    case standard = "Padrão"
    case cinematic = "Cinemática"
    case cinematicExtended = "Cinemática+"
    var id: String { rawValue }

    var avMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        case .cinematicExtended: return .cinematicExtended
        }
    }

    var note: String {
        switch self {
        case .off: return "Imagem inteira, sem suavizar."
        case .standard: return "Suaviza tremores leves."
        case .cinematic: return "Mais suave; recorta um pouco."
        case .cinematicExtended: return "A mais forte, para andar e correr."
        }
    }
}

/// Qualidade (taxa de bits) do vídeo. O valor bruto fica salvo nos ajustes: não mudar.
enum QualityChoice: String, CaseIterable, Identifiable, Codable {
    case low = "Baixo"
    case medium = "Médio"
    case high = "Alto"
    var id: String { rawValue }

    /// Nome mostrado ("a qualidade" é feminino); o valor salvo continua o mesmo.
    var label: String {
        switch self {
        case .low: return "Baixa"
        case .medium: return "Média"
        case .high: return "Alta"
        }
    }

    var factor: Double {
        switch self {
        case .low: return 0.6
        case .medium: return 1.0
        case .high: return 1.6
        }
    }

    var note: String {
        switch self {
        case .low: return "Arquivos menores."
        case .medium: return "Equilíbrio entre detalhe e espaço."
        case .high: return "Mais detalhe; arquivos maiores."
        }
    }
}

enum FileFormat: String, CaseIterable, Identifiable, Codable {
    case mp4 = "MP4"
    case mov = "MOV"
    var id: String { rawValue }

    var fileType: AVFileType { self == .mov ? .mov : .mp4 }
}

/// Velocidade da troca de zoom durante a gravação. O valor bruto fica salvo nos ajustes: não mudar.
enum ZoomTransition: String, CaseIterable, Identifiable, Codable {
    case instant = "instantanea"
    case fast = "rapida"
    case smooth = "suave"
    case cinema = "cinema"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .instant: return "Instantânea"
        case .fast: return "Rápida"
        case .smooth: return "Suave"
        case .cinema: return "Cinema"
        }
    }

    /// Duração da troca pelos botões (s). 0 = como antes (rampa rápida do iOS).
    var duration: Double {
        switch self {
        case .instant: return 0
        case .fast: return 0.4
        case .smooth: return 1.0
        case .cinema: return 2.0
        }
    }

    /// Amortecimento da pinça (constante de tempo, s). 0 = segue o dedo direto.
    var pinchLag: Double {
        switch self {
        case .instant: return 0
        case .fast: return 0.08
        case .smooth: return 0.18
        case .cinema: return 0.35
        }
    }

    var note: String {
        switch self {
        case .instant: return "Troca seca, como no app Câmera."
        case .fast: return "Transição curta e discreta."
        case .smooth: return "Acelera e freia em cerca de 1 s."
        case .cinema: return "Movimento lento, de cinema (2 s)."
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
    var zoomTransition: ZoomTransition = .cinema
    var quality: QualityChoice = .medium
    var fileFormat: FileFormat = .mp4
    var formatLabels = true
    var socialGuide: SocialGuide = .off
    /// Clipe do marcador: segundos antes e depois da marca (3, 5 ou 10).
    var clipSeconds = 3
    var autoFrame = false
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
        zoomTransition = (try? c.decodeIfPresent(ZoomTransition.self, forKey: .zoomTransition)) ?? d.zoomTransition
        quality = (try? c.decodeIfPresent(QualityChoice.self, forKey: .quality)) ?? d.quality
        fileFormat = (try? c.decodeIfPresent(FileFormat.self, forKey: .fileFormat)) ?? d.fileFormat
        formatLabels = (try? c.decodeIfPresent(Bool.self, forKey: .formatLabels)) ?? d.formatLabels
        socialGuide = (try? c.decodeIfPresent(SocialGuide.self, forKey: .socialGuide)) ?? d.socialGuide
        clipSeconds = (try? c.decodeIfPresent(Int.self, forKey: .clipSeconds)) ?? d.clipSeconds
        autoFrame = (try? c.decodeIfPresent(Bool.self, forKey: .autoFrame)) ?? d.autoFrame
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
        return Int(min(max(base * pixels * fpsFactor * quality.factor, 3_000_000), 160_000_000))
    }

    /// A faixa inteira se move (segue a pessoa) e é vista mais ampliada: recebe 1,8× mais bits.
    func bandBitrate(for size: CGSize) -> Int {
        min(Int(Double(bitrate(for: size)) * 1.8), 160_000_000)
    }

    /// Megabytes por minuto somando os arquivos que este modo grava.
    func megabytesPerMinute(frame: CGSize, band: CGSize) -> Int {
        var bits = 0
        if mode.recordsVertical { bits += bitrate(for: frame) }
        if mode.recordsHorizontal { bits += bandBitrate(for: band) }
        return Int(Double(bits) / 8 * 60 * 1.05 / 1_000_000)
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

    /// Ajustes salvos, para telas que não recebem o SettingsStore (ex.: galeria).
    static func saved() -> CaptureSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(CaptureSettings.self, from: data) else { return CaptureSettings() }
        return saved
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
