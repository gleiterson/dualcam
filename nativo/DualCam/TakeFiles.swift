import AVFoundation

/// Caminho de um take até a entrega.
///
/// O vídeo é gravado em blocos, num MOV dentro de uma pasta interna: se o app fechar no meio,
/// o que já foi gravado continua abrindo. Ao parar, vira o arquivo final (MP4 ou MOV) sem recomprimir.
/// Um MOV que ainda estiver na pasta interna quando o app abre é de um take interrompido.
enum TakeFiles {
    /// Junta o take num arquivo final em `folder` e apaga o MOV interno.
    /// Se a troca para MP4 falhar (ex.: sem espaço), entrega o próprio MOV: o take nunca se perde.
    /// `rewrite`: reescreve também o MOV (take interrompido, que ficou sem o fechamento).
    static func deliver(_ raw: URL, to folder: URL, as type: AVFileType, rewrite: Bool = false) async -> URL? {
        let base = raw.deletingPathExtension().lastPathComponent
        if type != .mov || rewrite {
            let dst = folder.appendingPathComponent("\(base).\(type == .mov ? "mov" : "mp4")")
            if await remux(raw, to: dst, as: type) {
                try? FileManager.default.removeItem(at: raw)
                return dst
            }
            log("\(raw.lastPathComponent): entregue em MOV (não deu para reescrever)")
        }
        return move(raw, to: folder)
    }

    /// Leva o arquivo como está. Mesmo disco: é instantâneo e não gasta espaço.
    static func move(_ raw: URL, to folder: URL) -> URL? {
        let dst = folder.appendingPathComponent(raw.lastPathComponent)
        do {
            if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
            try FileManager.default.moveItem(at: raw, to: dst)
            return dst
        } catch {
            log("ERRO ao mover \(raw.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Dá para assistir? (tem imagem e pelo menos meio segundo)
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let duration = try? await asset.load(.duration) else { return false }
        return CMTimeGetSeconds(duration) >= 0.5
    }

    /// Copia imagem e som sem recomprimir e confere a duração antes de aceitar.
    private static func remux(_ source: URL, to dst: URL, as type: AVFileType) async -> Bool {
        try? FileManager.default.removeItem(at: dst)
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return false }
        session.outputURL = dst
        session.outputFileType = type
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { c.resume() }
        }
        if session.status == .completed,
           let before = try? await asset.load(.duration),
           let after = try? await AVURLAsset(url: dst).load(.duration),
           abs(CMTimeGetSeconds(before) - CMTimeGetSeconds(after)) < 0.2 {
            return true
        }
        log("ERRO ao fechar \(dst.lastPathComponent): \(session.error?.localizedDescription ?? "duração diferente")")
        try? FileManager.default.removeItem(at: dst)
        return false
    }
}
