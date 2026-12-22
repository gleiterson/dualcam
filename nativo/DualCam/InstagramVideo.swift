import AVFoundation
import Photos

/// Versão do vídeo para o Instagram: um arquivo temporário só para o envio. Nada é criado no álbum.
enum InstagramVideo {
    /// A cor é a que o vídeo tem hoje. Se foi posta pelo FlowTake, parte do original: comprime uma vez só.
    static func make(from asset: PHAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let luts = await Task.detached(priority: .userInitiated) { Lut.builtIn + LutLibrary.imported() }.value
        guard let input = await PhotoLibrary.editingInput(for: asset, known: Set(luts.map(\.id))),
              let video = input.audiovisualAsset else { throw LutExporter.Failure.stopped("o vídeo não abriu") }
        let edit = ColorEdit(input.adjustmentData)
        let looks = (edit?.layers ?? []).compactMap { layer in
            luts.first { $0.id == layer.lut }.map { (cube: $0.cube, intensity: layer.intensity) }
        }
        try await LutExporter.checkSpace(for: video, output: .instagram)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Instagram", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = ((PhotoLibrary.filename(of: asset) ?? "FlowTake") as NSString).deletingPathExtension
        let url = folder.appendingPathComponent("\(name)_instagram.mp4")
        let begin = Date()
        try await LutExporter.export(video, to: url, lut: LutFilter(LutCube.stack(looks)),
                                     output: .instagram, progress: progress)
        withExtendedLifetime(input) {}
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        log("Instagram: \(looks.count) LUT(s) • \(bytes / 1_000_000) MB • \(Int(asset.duration)) s de vídeo em \(Int(Date().timeIntervalSince(begin))) s")
        return url
    }
}
