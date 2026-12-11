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
    /// Alvo: centro do rosto e topo da cabeça (0 = topo do quadro, 1 = base).
    struct Target { var center: CGFloat; var headTop: CGFloat }
    private var target: Target?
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
            let previous = self.target?.center
            self.lock.unlock()

            // 1º: o rosto (mais preciso). 2º: a parte de cima do corpo (pessoa de costas ou longe).
            // O retângulo do rosto do Vision vai das sobrancelhas ao queixo: a testa e o cabelo
            // ficam acima dele (~45% da altura do rosto).
            var found: Target?
            if let face = Self.best(faces.results?.map(\.boundingBox) ?? [], near: previous) {
                let top = 1 - face.maxY, bottom = 1 - face.minY
                // Centro do próprio rosto (entre olhos e boca); testa só para garantir o respiro.
                found = Target(center: (top + bottom) / 2, headTop: top - face.height * 0.3)
            } else if let body = Self.best(bodies.results?.map(\.boundingBox) ?? [], near: previous) {
                let headTop = 1 - body.maxY
                found = Target(center: headTop + body.height * 0.15, headTop: headTop)
            }
            guard let found else { return }
            self.lock.lock()
            self.target = Target(center: min(max(found.center, 0), 1), headTop: min(max(found.headTop, 0), 1))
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
    func currentTarget() -> Target? {
        lock.lock(); defer { lock.unlock() }
        guard let target, CACurrentMediaTime() - targetTime < 1.0 else { return nil }
        return target
    }

    func reset() {
        lock.lock(); target = nil; lock.unlock()
    }
}
