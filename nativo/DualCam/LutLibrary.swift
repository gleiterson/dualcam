import Foundation

/// LUTs importadas pelo usuário, guardadas já convertidas numa pasta interna do app.
enum LutLibrary {
    private struct Stored: Codable {
        let name: String
        let size: Int
        let values: Data
    }

    /// Maior arquivo aceito (uma .cube de 65 pontos tem cerca de 8 MB).
    private static let maxBytes = 60_000_000

    private static var folder: URL {
        let url = AppFolders.privada.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Em ordem alfabética.
    static func imported() -> [Lut] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "lut" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let stored = try? PropertyListDecoder().decode(Stored.self, from: data) else {
                log("LUT ilegível: \(url.lastPathComponent)")
                return nil
            }
            let values = stored.values.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard values.count == stored.size * stored.size * stored.size * 3 else { return nil }
            return lut(id: url.lastPathComponent, name: stored.name, cube: LutCube(size: stored.size, values: values))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Lê um .cube escolhido no app Arquivos e guarda no app.
    static func add(_ url: URL) throws -> Lut {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "cube" else { throw LutError.notCube }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes <= maxBytes else { throw LutError.badSize }
        let cube = try LutCube.parse(try Data(contentsOf: url))
        let name = url.deletingPathExtension().lastPathComponent
        let stored = Stored(name: name, size: cube.size, values: cube.values.withUnsafeBytes { Data($0) })
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let id = UUID().uuidString + ".lut"
        try encoder.encode(stored).write(to: folder.appendingPathComponent(id), options: .atomic)
        let new = lut(id: id, name: name, cube: cube)
        log("LUT importada: \(name) • \(cube.size) pontos\(new.expectsLog ? " • para Log" : "")")
        return new
    }

    static func remove(_ lut: Lut) {
        guard lut.imported else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(lut.id))
    }

    private static func lut(id: String, name: String, cube: LutCube) -> Lut {
        Lut(id: id, name: name, cube: cube, imported: true, expectsLog: cube.expectsLog)
    }
}
