import AVFoundation
import CoreGraphics
import CoreMotion
import Combine
import UIKit

// MARK: - Zebra e histograma

enum FrameAnalyzer {
    struct Result {
        let histogram: [Float]   // 32 barras, 0...1
        let zebra: CGImage?
    }

    /// Recebe um quadro pequeno (ex.: 72 px de largura), já em pé.
    static func analyze(_ image: CGImage, zebra: Bool, histogram: Bool) -> Result? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: info),
              let mask = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: space, bitmapInfo: info) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let src = ctx.data?.assumingMemoryBound(to: UInt8.self),
              let dst = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        var bins = [Float](repeating: 0, count: 32)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r = Float(src[i]), g = Float(src[i + 1]), b = Float(src[i + 2])
                let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                bins[min(31, Int(l) >> 3)] += 1
                if zebra && l >= 242 && (x + y) % 4 < 2 {
                    dst[i] = 255; dst[i + 1] = 255; dst[i + 2] = 255; dst[i + 3] = 210
                }
            }
        }
        let maxBin = max(bins.max() ?? 1, 1)
        let normalized = bins.map { $0 / maxBin }
        return Result(histogram: histogram ? normalized : [], zebra: zebra ? mask.makeImage() : nil)
    }
}

// MARK: - Miniaturas

enum Thumbnails {
    static func make(for url: URL, maxSide: CGFloat) -> UIImage? {
        if url.pathExtension.lowercased() == "mp4" {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxSide, height: maxSide)
            if let cg = try? generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) {
                return UIImage(cgImage: cg)
            }
            return nil
        }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let scale = maxSide / max(image.size.width, image.size.height, 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

// MARK: - Nível (acelerômetro)

final class MotionLevel: ObservableObject {
    @Published var angle: Double = 0      // radianos; 0 = celular reto
    @Published var isUpright = true

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            let a = atan2(g.x, -g.y)
            self.angle = self.angle * 0.7 + a * 0.3
            self.isUpright = abs(g.z) < 0.8
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }
}

// MARK: - Gravações guardadas no app

struct RecordingSession: Identifiable {
    let id: String              // "20261210_104832"
    let date: Date
    var files: [URL]
    var isPhoto: Bool { files.allSatisfy { $0.pathExtension.lowercased() == "jpg" } }
    var totalBytes: Int {
        files.reduce(0) { sum, url in
            sum + ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        }
    }
}

final class RecordingStore: ObservableObject {
    @Published var sessions: [RecordingSession] = []

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: RecordingFiles.folder,
                                                                  includingPropertiesForKeys: nil)) ?? []
        var map: [String: RecordingSession] = [:]
        let parser = DateFormatter()
        parser.dateFormat = "yyyyMMdd_HHmmss"
        for url in files where ["mp4", "jpg"].contains(url.pathExtension.lowercased()) {
            // DualCam_20261210_104832_vertical_9x16.mp4
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
            guard parts.count >= 3 else { continue }
            let key = "\(parts[1])_\(parts[2])"
            let date = parser.date(from: key) ?? Date.distantPast
            if map[key] == nil { map[key] = RecordingSession(id: key, date: date, files: []) }
            map[key]?.files.append(url)
        }
        sessions = map.values
            .map { s in
                var copy = s
                copy.files.sort { $0.lastPathComponent.contains("vertical") && !$1.lastPathComponent.contains("vertical") }
                return copy
            }
            .sorted { $0.date > $1.date }
    }

    func delete(_ session: RecordingSession) {
        for url in session.files { try? FileManager.default.removeItem(at: url) }
        reload()
    }

    func deleteAll() {
        for s in sessions { for url in s.files { try? FileManager.default.removeItem(at: url) } }
        reload()
    }
}
