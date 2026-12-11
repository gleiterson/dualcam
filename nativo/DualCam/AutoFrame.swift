import Vision
import CoreImage
import QuartzCore

/// Enquadramento automático: acha a pessoa no quadro e diz para onde a faixa deve ir.
/// Tudo no aparelho (Vision), sem enviar nada para fora.
final class AutoFramer {
    private let queue = DispatchQueue(label: "flowtake.autoframe", qos: .utility)
    private let lock = NSLock()
    private var busy = false
    private var lastRun: CFTimeInterval = 0
    /// Centro vertical da pessoa (0 = topo do quadro, 1 = base) e quando foi visto.
    private var target: CGFloat?
    private var targetTime: CFTimeInterval = 0

    /// Manda um quadro para análise (no máximo ~14 por segundo, um por vez).
    func submit(_ image: CIImage) {
        let now = CACurrentMediaTime()
        lock.lock()
        let skip = busy || now - lastRun < 0.07
        if !skip { busy = true; lastRun = now }
        lock.unlock()
        if skip { return }

        let scale = 480.0 / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        queue.async {
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            let faces = VNDetectFaceRectanglesRequest()
            let bodies = VNDetectHumanRectanglesRequest()
            bodies.upperBodyOnly = true
            let handler = VNImageRequestHandler(ciImage: small, options: [:])
            do { try handler.perform([faces, bodies]) } catch { return }
            self.lock.lock()
            let previous = self.target
            self.lock.unlock()

            // 1º: o rosto (mais preciso). 2º: a parte de cima do corpo (pessoa de costas ou longe).
            var y: CGFloat?
            if let face = Self.best(faces.results?.map(\.boundingBox) ?? [], near: previous) {
                y = 1 - face.midY                                   // centro do rosto
            } else if let body = Self.best(bodies.results?.map(\.boundingBox) ?? [], near: previous) {
                y = 1 - (body.maxY - body.height * 0.18)            // onde costuma estar o rosto
            }
            guard let y else { return }
            self.lock.lock()
            self.target = min(max(y, 0), 1)
            self.targetTime = CACurrentMediaTime()
            self.lock.unlock()
        }
    }

    /// A maior; com várias parecidas, a mais perto de onde já estava (não pula de pessoa).
    private static func best(_ boxes: [CGRect], near prev: CGFloat?) -> CGRect? {
        boxes.max { score($0, prev) < score($1, prev) }
    }

    private static func score(_ r: CGRect, _ prev: CGFloat?) -> CGFloat {
        var s = r.width * r.height
        if let prev { s -= abs((1 - r.midY) - prev) * 0.08 }
        return s
    }

    /// Último alvo visto há pouco (some depois de 1,5 s sem ver ninguém: a faixa fica parada).
    func currentTarget() -> CGFloat? {
        lock.lock(); defer { lock.unlock() }
        guard let target, CACurrentMediaTime() - targetTime < 1.0 else { return nil }
        return target
    }

    func reset() {
        lock.lock(); target = nil; lock.unlock()
    }
}
