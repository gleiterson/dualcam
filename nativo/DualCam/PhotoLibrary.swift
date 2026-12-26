import Photos
import UIKit
import AVFoundation
import Combine

/// Álbum "FlowTake" no app Fotos: onde as gravações ficam e de onde a galeria do app lê.
enum PhotoLibrary {
    static let albumName = "FlowTake"
    /// Nome antigo (versões de teste): o álbum é renomeado na primeira vez.
    static let legacyAlbumName = "DualCam"

    static var canRead: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return s == .authorized || s == .limited
    }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Encontra (ou cria) o álbum DualCam.
    static func album() async throws -> PHAssetCollection {
        if let existing = findAlbum() { return existing }
        if let old = findAlbum(named: legacyAlbumName) {
            try? await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: old)?.title = albumName
            }
            return old
        }
        let box = IDBox()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
            box.id = request.placeholderForCreatedAssetCollection.localIdentifier
        }
        if let id = box.id,
           let created = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return created
        }
        if let existing = findAlbum() { return existing }
        throw NSError(domain: "FlowTake", code: 2, userInfo: [NSLocalizedDescriptionKey: "Não consegui criar o álbum FlowTake"])
    }

    static func findAlbum(named name: String = albumName) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
    }

    /// Salva cortes e cópias com cor (vídeo ou foto) no álbum. Cada grupo (o mesmo trecho em 9:16 e 16:9) recebe a mesma data,
    /// e grupos diferentes ficam 2 s afastados, para a galeria juntar certo.
    static func saveClips(_ groups: [[URL]]) async throws {
        let collection = try await album()
        let base = Date()
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [PHObjectPlaceholder] = []
            for (i, group) in groups.enumerated() {
                for url in group {
                    let request = PHAssetCreationRequest.forAsset()
                    request.creationDate = base.addingTimeInterval(Double(i) * 2)
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = url.lastPathComponent
                    request.addResource(with: url.pathExtension.lowercased() == "jpg" ? .photo : .video, fileURL: url, options: options)
                    if let p = request.placeholderForCreatedAsset { placeholders.append(p) }
                }
            }
            PHAssetCollectionChangeRequest(for: collection)?.addAssets(placeholders as NSArray)
        }
    }

    /// Salva os arquivos no álbum, todos com a mesma data (assim a galeria sabe que são da mesma tomada).
    static func save(_ items: [ReviewItem], date: Date) async throws {
        let collection = try await album()
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [PHObjectPlaceholder] = []
            for item in items {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = date
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = item.url.lastPathComponent
                request.addResource(with: item.isVideo ? .video : .photo, fileURL: item.url, options: options)
                if let p = request.placeholderForCreatedAsset { placeholders.append(p) }
            }
            PHAssetCollectionChangeRequest(for: collection)?.addAssets(placeholders as NSArray)
        }
    }

    /// Itens do álbum, do mais novo para o mais antigo.
    static func fetchAssets() -> [PHAsset] {
        guard canRead, let collection = findAlbum() ?? findAlbum(named: legacyAlbumName) else { return [] }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(in: collection, options: options)
        var list: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in list.append(asset) }
        return list
    }

    static func thumbnail(for asset: PHAsset, side: CGFloat) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.resizeMode = .fast
            let scale = UIScreen.main.scale
            PHImageManager.default().requestImage(for: asset,
                                                  targetSize: CGSize(width: side * scale, height: side * scale),
                                                  contentMode: .aspectFill,
                                                  options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// Nome do arquivo gravado. Num vídeo editado o Fotos guarda vários arquivos; vale o do original.
    static func filename(of asset: PHAsset) -> String? {
        let all = PHAssetResource.assetResources(for: asset)
        return (all.first { $0.type == .video || $0.type == .photo } ?? all.first)?.originalFilename
    }

    /// Tem LUT do app, no lugar ou por ser cópia com cor.
    static func hasColor(_ asset: PHAsset, name: String?) -> Bool {
        name?.contains("_cor") == true || asset.adjustmentFormatIdentifier == ColorEdit.format
    }

    /// O mesmo item com os dados de agora (depois de uma edição, o objeto antigo fica desatualizado).
    static func fresh(_ asset: PHAsset) -> PHAsset {
        PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject ?? asset
    }

    // MARK: Edição no lugar (o Fotos guarda o original)

    /// Abre o vídeo ou a foto para editar. Se a cor atual foi posta pelo FlowTake com LUTs de `known`, vem o
    /// original e a receita da edição; senão, vem o vídeo como está hoje.
    static func editingInput(for asset: PHAsset, known: Set<String>) async -> PHContentEditingInput? {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            ColorEdit(data).map { $0.layers.allSatisfy { known.contains($0.lut) } } ?? false
        }
        let current = fresh(asset)
        return await withCheckedContinuation { continuation in
            current.requestContentEditingInput(with: options) { input, _ in continuation.resume(returning: input) }
        }
    }

    /// Troca o conteúdo dos vídeos, tudo numa confirmação só.
    static func replace(_ edits: [(PHAsset, PHContentEditingOutput)]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for (asset, output) in edits { PHAssetChangeRequest(for: asset).contentEditingOutput = output }
        }
    }

    static func revert(_ assets: [PHAsset]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for asset in assets { PHAssetChangeRequest(for: asset).revertAssetContentToOriginal() }
        }
    }

    static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let asset = fresh(asset)
        return await playerItem(current: asset)
    }

    private static func playerItem(current asset: PHAsset) async -> AVPlayerItem? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }

    static func fullImage(for asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: fresh(asset), targetSize: PHImageManagerMaximumSize,
                                                  contentMode: .aspectFit, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// Copia o vídeo ou a foto, como está hoje, para uma pasta temporária (para enviar por WhatsApp, AirDrop etc.).
    static func exportFile(for asset: PHAsset) async -> URL? {
        let asset = fresh(asset)
        let all = PHAssetResource.assetResources(for: asset)
        // Com cor aplicada no lugar, o que vale é a versão editada, com o nome do original.
        guard let resource = all.first(where: { $0.type == .fullSizeVideo || $0.type == .fullSizePhoto })
                ?? all.first(where: { $0.type == .video || $0.type == .photo }) else { return nil }
        var name = filename(of: asset) ?? resource.originalFilename
        let ext = (resource.originalFilename as NSString).pathExtension
        if !ext.isEmpty, ext.lowercased() != (name as NSString).pathExtension.lowercased() {
            name = "\((name as NSString).deletingPathExtension).\(ext.lowercased())"
        }
        // Uma pasta por versão: depois de editar, não reaproveita a cópia antiga.
        let version = String(Int(asset.modificationDate?.timeIntervalSince1970 ?? 0))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Enviar", isDirectory: true)
            .appendingPathComponent(version, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        // Copia com outro nome e só troca no fim: um toque repetido nunca pega um arquivo pela metade.
        let partial = folder.appendingPathComponent("\(UUID().uuidString).parcial")
        let begin = Date()
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: partial, options: options)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: url)
            }
            log("Envio: \(name) pronto em \(String(format: "%.1f", Date().timeIntervalSince(begin))) s")
            return url
        } catch {
            try? FileManager.default.removeItem(at: partial)
            log("ERRO ao preparar envio: \(error.localizedDescription)")
            return nil
        }
    }

    /// Itens do álbum com estes nomes de arquivo (para apagar um take a partir da revisão).
    static func assets(named names: Set<String>) async -> [PHAsset] {
        await Task.detached(priority: .userInitiated) {
            fetchAssets().filter { a in
                PHAssetResource.assetResources(for: a).contains { names.contains($0.originalFilename) }
            }
        }.value
    }

    /// Limpa as cópias temporárias (envio, cortes, cor e Instagram). Chamado ao abrir o app.
    static func cleanTemporaryCopies() {
        let tmp = FileManager.default.temporaryDirectory
        for folder in ["Enviar", "Cortes", "Cor", "Instagram"] {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(folder, isDirectory: true))
        }
    }

    /// Apaga (o iOS pede confirmação e manda para "Apagados recentemente").
    static func delete(_ assets: [PHAsset]) async -> Bool {
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            return true
        } catch {
            log("Apagar cancelado/erro: \(error.localizedDescription)")
            return false
        }
    }
}

/// Receita da cor aplicada num vídeo do álbum. Fica guardada no Fotos, junto da edição.
struct ColorEdit: Codable {
    struct Layer: Codable, Equatable {
        var lut: String
        var name: String
        var intensity: Double
    }
    /// Na ordem em que são aplicadas.
    var layers: [Layer]

    static let format = "com.gleiterson.flowtake.cor"
    /// 1 = uma LUT só; 2 = camadas.
    private static let version = "2"

    init(layers: [Layer]) { self.layers = layers }

    init?(_ data: PHAdjustmentData?) {
        guard let data, data.formatIdentifier == Self.format else { return nil }
        if data.formatVersion == Self.version, let edit = try? JSONDecoder().decode(ColorEdit.self, from: data.data) {
            self = edit
        } else if data.formatVersion == "1", let one = try? JSONDecoder().decode(Layer.self, from: data.data) {
            layers = [one]
        } else {
            return nil
        }
    }

    func adjustmentData() throws -> PHAdjustmentData {
        PHAdjustmentData(formatIdentifier: Self.format, formatVersion: Self.version, data: try JSONEncoder().encode(self))
    }
}

private final class IDBox: @unchecked Sendable {
    var id: String?
}

/// Uma tomada: 9:16 e/ou 16:9 com a mesma data.
struct Take: Identifiable {
    let id: String
    let date: Date
    var assets: [PHAsset]
    /// Nome do arquivo de cada item (id → nome), para cor, marcas e tipo de corte.
    var names: [String: String] = [:]
    // Calculados uma vez, fora da tela: a lista só lê (E19).
    /// Quantas marcas o take tem.
    var markCount = 0
    /// Algum vídeo tem LUT do app (no lugar ou em cópia).
    var colored = false
    /// Quais vídeos vieram da faixa azul (id).
    var bands: Set<String> = []

    /// "Cor" e o tipo de corte.
    var tags: [String] { (colored ? ["Cor"] : []) + [cutKind].compactMap { $0 } }
    /// "Clipe", "Parte" ou "Trecho" quando o take saiu da tesoura.
    var cutKind: String? {
        guard let n = names.values.first else { return nil }
        if n.contains("_clipe_") { return "Clipe" }
        if n.contains("_parte") { return "Parte" }
        if n.contains("_trecho_") { return "Trecho" }
        return nil
    }
    var isPhoto: Bool { assets.allSatisfy { $0.mediaType == .image } }

    /// 9:16 primeiro.
    var sorted: [PHAsset] {
        assets.sorted { ($0.pixelHeight > $0.pixelWidth) && !($1.pixelHeight > $1.pixelWidth) }
    }
}

final class TakeStore: ObservableObject {
    @Published var takes: [Take] = []
    @Published var hasAccess = PhotoLibrary.canRead

    @MainActor
    func reload() async {
        if !PhotoLibrary.canRead {
            hasAccess = await PhotoLibrary.requestAccess()
        } else {
            hasAccess = true
        }
        guard hasAccess else { takes = []; return }
        takes = await Task.detached(priority: .userInitiated) { Self.build() }.value
    }

    /// Lê o álbum e monta os takes com tudo o que a lista mostra. Fora da tela.
    private static func build() -> [Take] {
        let assets = PhotoLibrary.fetchAssets(), marks = MarkerStore.all()
        var groups: [Take] = []
        for asset in assets {
            let date = asset.creationDate ?? .distantPast
            let id = asset.localIdentifier
            let name = PhotoLibrary.filename(of: asset)
            if let last = groups.indices.last, abs(groups[last].date.timeIntervalSince(date)) < 1.5,
               groups[last].assets.count < 2 {
                groups[last].assets.append(asset)
                groups[last].names[id] = name
            } else {
                var take = Take(id: id, date: date, assets: [asset])
                take.names[id] = name
                groups.append(take)
            }
            let i = groups.count - 1
            if PhotoLibrary.hasColor(asset, name: name) { groups[i].colored = true }
            if let name {
                if MarkerStore.isBand(filename: name) { groups[i].bands.insert(id) }
                groups[i].markCount = max(groups[i].markCount, marks[MarkerStore.key(forFilename: name)]?.count ?? 0)
            }
        }
        return groups
    }
}
