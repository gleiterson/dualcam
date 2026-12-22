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

    /// Salva cortes no álbum. Cada grupo (o mesmo trecho em 9:16 e 16:9) recebe a mesma data,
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
                    request.addResource(with: .video, fileURL: url, options: options)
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

    static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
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
            PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize,
                                                  contentMode: .aspectFit, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// Copia o original para uma pasta temporária (para enviar por WhatsApp, AirDrop etc.).
    static func exportFile(for asset: PHAsset) async -> URL? {
        guard let resource = PHAssetResource.assetResources(for: asset)
            .first(where: { $0.type == .video || $0.type == .photo }) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Enviar", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(resource.originalFilename)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
            return url
        } catch {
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

    /// Limpa as cópias temporárias (envio, cortes e cor). Chamado ao abrir o app.
    static func cleanTemporaryCopies() {
        let tmp = FileManager.default.temporaryDirectory
        for folder in ["Enviar", "Cortes", "Cor"] {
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
    /// Quantas marcas o take tem.
    var markCount: Int {
        guard let n = names.values.first else { return 0 }
        return MarkerStore.markers(forFilename: n).count
    }
    /// "Cor" na cópia com LUT; "Clipe", "Parte" ou "Trecho" quando o take saiu da tesoura.
    var cutKind: String? {
        guard let n = names.values.first else { return nil }
        if n.contains("_cor") { return "Cor" }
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
        let (assets, names) = await Task.detached(priority: .userInitiated) { () -> ([PHAsset], [String: String]) in
            let list = PhotoLibrary.fetchAssets()
            var names: [String: String] = [:]
            for a in list {
                if let n = PHAssetResource.assetResources(for: a).first?.originalFilename { names[a.localIdentifier] = n }
            }
            return (list, names)
        }.value
        var groups: [Take] = []
        for asset in assets {
            let date = asset.creationDate ?? .distantPast
            let id = asset.localIdentifier
            if let last = groups.indices.last, abs(groups[last].date.timeIntervalSince(date)) < 1.5,
               groups[last].assets.count < 2 {
                groups[last].assets.append(asset)
                groups[last].names[id] = names[id]
            } else {
                var take = Take(id: id, date: date, assets: [asset])
                take.names[id] = names[id]
                groups.append(take)
            }
        }
        takes = groups
    }
}
