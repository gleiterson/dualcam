import SwiftUI
import AVFoundation

/// Marcas feitas durante a gravação. Ficam num arquivo do app, ligadas ao nome do take
/// (os dois vídeos do mesmo take compartilham as marcas).
enum MarkerStore {
    /// Pasta interna do app (antes ficava em Documentos e aparecia no app Arquivos).
    private static var fileURL: URL {
        let url = AppFolders.privada.appendingPathComponent("marcas.json")
        let old = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("marcas.json")
        if FileManager.default.fileExists(atPath: old.path) {
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: old)
            } else {
                try? FileManager.default.moveItem(at: old, to: url)   // leva as marcas que já existem
            }
        }
        return url
    }

    private static func load() -> [String: [Double]] {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return [:] }
        return dict
    }

    /// "FlowTake_20261210_191200_vertical_9x16.mov" → "FlowTake_20261210_191200"
    static func key(forFilename name: String) -> String {
        var base = (name as NSString).deletingPathExtension
        for suffix in ["_vertical_9x16", "_horizontal_16x9", "_9x16", "_16x9"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        return base
    }

    static func save(_ times: [Double], key: String) {
        guard !times.isEmpty else { return }
        var dict = load()
        dict[key] = times.sorted()
        if let data = try? JSONEncoder().encode(dict) { try? data.write(to: fileURL, options: .atomic) }
        log("Marcas salvas (\(times.count)) em \(key)")
    }

    /// Todas as marcas de uma vez, para montar o álbum lendo o arquivo uma vez só.
    static func all() -> [String: [Double]] { load() }

    static func markers(forFilename name: String) -> [Double] {
        load()[key(forFilename: name)] ?? []
    }

    // MARK: Cor de cada arquivo (amarelo = moldura, azul = faixa)

    private static let bandKey = "flowtake.bandVertical"

    /// Guarda qual arquivo do take veio da faixa azul (deitado, a faixa é o 9:16).
    static func saveBand(key: String, bandIsVertical: Bool) {
        var dict = UserDefaults.standard.dictionary(forKey: bandKey) as? [String: Bool] ?? [:]
        dict[key] = bandIsVertical
        UserDefaults.standard.set(dict, forKey: bandKey)
    }

    /// "FlowTake_20261210_191200_…" → "FlowTake_20261210_191200" (vale também para os cortes).
    private static func takeKey(_ name: String) -> String {
        let parts = name.split(separator: "_")
        guard parts.count >= 3, parts[0] == "FlowTake" else { return key(forFilename: name) }
        return parts[0...2].joined(separator: "_")
    }

    /// O arquivo veio da faixa azul? Sem registro (takes antigos): em pé, a faixa é o 16:9.
    static func isBand(filename name: String) -> Bool {
        let vertical = name.contains("vertical") || name.contains("9x16")
        let dict = UserDefaults.standard.dictionary(forKey: bandKey) as? [String: Bool] ?? [:]
        if let bandVertical = dict[takeKey(name)] { return vertical == bandVertical }
        return !vertical
    }

    static func color(forFilename name: String) -> Color {
        isBand(filename: name) ? .dcCyan : .dcAmber
    }
}

/// Fileira de marcas embaixo do vídeo: toque para pular para o momento.
struct MarkerChips: View {
    let markers: [Double]
    var tint: Color = .dcAmber
    let onSelect: (Double) -> Void

    var body: some View {
        if !markers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    ForEach(Array(markers.enumerated()), id: \.offset) { i, t in
                        Button { onSelect(t) } label: {
                            Text(Self.text(t))
                                .font(.scaled(14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Capsule().fill(tint))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Marca \(i + 1), \(Self.spoken(t))")
                        .accessibilityHint("Toca o vídeo a partir daqui")
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 44)
        }
    }

    /// "1 minuto e 12 segundos" para o VoiceOver.
    static func spoken(_ t: Double) -> String {
        let s = Int(t.rounded(.down)), m = s / 60, r = s % 60
        let sec = r == 1 ? "1 segundo" : "\(r) segundos"
        guard m > 0 else { return sec }
        return (m == 1 ? "1 minuto" : "\(m) minutos") + (r > 0 ? " e \(sec)" : "")
    }

    static func text(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Começa um pouco antes da marca: normalmente se marca logo depois do momento bom.
    static func seekTime(for t: Double) -> CMTime {
        CMTime(seconds: max(0, t - 2), preferredTimescale: 600)
    }
}

// MARK: - Guias das redes

/// Onde ficam os botões e a legenda de cada rede no vídeo 9:16 (valores aproximados).
enum SocialGuide: String, CaseIterable, Identifiable, Codable {
    case off = "Desligado"
    case tiktok = "TikTok"
    case reels = "Reels"
    case shorts = "Shorts"
    var id: String { rawValue }

    /// Zonas no 9:16 em pé, de 0 a 1 (x, y, largura, altura).
    var zones: [CGRect] {
        switch self {
        case .off: return []
        case .tiktok: return [CGRect(x: 0, y: 0, width: 1, height: 0.08),
                              CGRect(x: 0.87, y: 0.40, width: 0.13, height: 0.42),
                              CGRect(x: 0, y: 0.80, width: 1, height: 0.20)]
        case .reels: return [CGRect(x: 0, y: 0, width: 1, height: 0.10),
                             CGRect(x: 0.87, y: 0.50, width: 0.13, height: 0.32),
                             CGRect(x: 0, y: 0.80, width: 1, height: 0.20)]
        case .shorts: return [CGRect(x: 0, y: 0, width: 1, height: 0.08),
                              CGRect(x: 0.86, y: 0.45, width: 0.14, height: 0.37),
                              CGRect(x: 0, y: 0.82, width: 1, height: 0.18)]
        }
    }

    /// Leva uma zona do 9:16 em pé para a tela, conforme o jeito que o celular está.
    static func screenRect(_ z: CGRect, in r: CGRect, orientation: HoldOrientation) -> CGRect {
        switch orientation {
        case .portrait:
            return CGRect(x: r.minX + z.minX * r.width, y: r.minY + z.minY * r.height,
                          width: z.width * r.width, height: z.height * r.height)
        case .upsideDown:
            return CGRect(x: r.maxX - z.maxX * r.width, y: r.maxY - z.maxY * r.height,
                          width: z.width * r.width, height: z.height * r.height)
        case .landscapeLeft:   // em cima para quem segura = direita da tela
            return CGRect(x: r.maxX - z.maxY * r.width, y: r.minY + z.minX * r.height,
                          width: z.height * r.width, height: z.width * r.height)
        case .landscapeRight:  // em cima para quem segura = esquerda da tela
            return CGRect(x: r.minX + z.minY * r.width, y: r.maxY - z.maxX * r.height,
                          width: z.height * r.width, height: z.width * r.height)
        }
    }
}

// MARK: - Cortes nas marcas

/// Corta vídeos sem recodificar (rápido e sem perder qualidade). O original não é alterado.
enum ClipMaker {
    enum Job: Equatable {
        case clip(Double, after: Bool)  // clipe de uma marca: da anterior até ela (antes) ou dela até a próxima (depois)
        case split            // uma parte para cada trecho entre as marcas
        case between(Double, Double)  // só o trecho de uma marca até outra
    }

    /// Trechos (em segundos) que um pedido gera.
    static func ranges(for job: Job, markers: [Double], duration: Double, seconds: Double) -> [ClosedRange<Double>] {
        switch job {
        case .clip(let t, let after):
            // A margem (`seconds`, 0 = desligada) entra no lado oposto ao da escolha,
            // para não cortar uma fala no meio da marca.
            let sorted = markers.sorted()
            var start: Double, end: Double
            if after {
                start = max(0, t - seconds)
                end = sorted.first(where: { $0 > t + 0.01 }) ?? duration
            } else {
                start = sorted.last(where: { $0 < t - 0.01 }) ?? 0
                end = min(duration, t + seconds)
            }
            // Trava: nenhum clipe com menos de 1 s.
            if end - start < 1 { end = min(duration, start + 1) }
            if end - start < 1 { start = max(0, end - 1) }
            return end - start >= 0.5 ? [start...end] : []
        case .between(let a, let b):
            // `seconds` = margem opcional em cada ponta (0 = exatamente entre as marcas).
            let start = max(0, min(a, b) - seconds), end = min(duration, max(a, b) + seconds)
            return end - start >= 0.5 ? [start...end] : []
        case .split:
            let cuts = markers.filter { $0 > 0.5 && $0 < duration - 0.5 }.sorted()
            let bounds = [0] + cuts + [duration]
            return zip(bounds, bounds.dropFirst()).compactMap { a, b in b - a >= 1 ? a...b : nil }
        }
    }

    static func name(base: String, job: Job, index: Int, ext: String) -> String {
        switch job {
        case .clip(let t, _):
            let s = Int(t.rounded(.down))
            return "\(base)_clipe_\(s / 60)m\(String(format: "%02d", s % 60))s.\(ext)"
        case .split:
            return "\(base)_parte\(index + 1).\(ext)"
        case .between(let a, let b):
            func t(_ v: Double) -> String { let s = Int(v.rounded(.down)); return "\(s / 60)m\(String(format: "%02d", s % 60))s" }
            return "\(base)_trecho_\(t(a))-\(t(b)).\(ext)"
        }
    }

    /// Corta `source` em cada trecho; devolve os arquivos criados (na ordem dos trechos).
    static func cut(_ source: URL, ranges: [ClosedRange<Double>], job: Job,
                    progress: (() -> Void)? = nil) async -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cortes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (source.lastPathComponent as NSString).deletingPathExtension
        let ext = source.pathExtension.isEmpty ? "mp4" : source.pathExtension.lowercased()
        var out: [URL] = []
        for (i, r) in ranges.enumerated() {
            if Task.isCancelled { break }
            let dst = folder.appendingPathComponent(name(base: base, job: job, index: i, ext: ext))
            if await export(source, range: r, to: dst) { out.append(dst) }
            progress?()
        }
        return out
    }

    private static func export(_ source: URL, range: ClosedRange<Double>, to dst: URL) async -> Bool {
        try? FileManager.default.removeItem(at: dst)
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            log("ERRO corte: sem sessão de exportação")
            return false
        }
        session.outputURL = dst
        session.outputFileType = dst.pathExtension == "mov" ? .mov : .mp4
        session.timeRange = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                        end: CMTime(seconds: range.upperBound, preferredTimescale: 600))
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { c.resume() }
        }
        if session.status == .completed {
            log("Corte salvo: \(dst.lastPathComponent)")
            return true
        }
        log("ERRO corte \(dst.lastPathComponent): \(session.error?.localizedDescription ?? "status \(session.status.rawValue)")")
        return false
    }
}
