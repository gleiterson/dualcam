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

    /// Manda um quadro para análise (no máximo ~8 por segundo, um por vez).
    func submit(_ image: CIImage) {
        let now = CACurrentMediaTime()
        lock.lock()
        let skip = busy || now - lastRun < 0.12
        if !skip { busy = true; lastRun = now }
        lock.unlock()
        if skip { return }

        let scale = 384.0 / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        queue.async {
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            let request = VNDetectHumanRectanglesRequest()
            request.upperBodyOnly = true
            let handler = VNImageRequestHandler(ciImage: small, options: [:])
            do { try handler.perform([request]) } catch { return }
            guard let people = request.results, !people.isEmpty else { return }
            self.lock.lock()
            let previous = self.target
            self.lock.unlock()
            // Fica com a pessoa maior; com várias parecidas, a mais perto de onde já estava.
            let best = people.max { a, b in
                score(a.boundingBox, previous) < score(b.boundingBox, previous)
            }
            guard let box = best?.boundingBox else { return }
            // Vision: origem embaixo. Mira um pouco acima do centro (rosto e ombros).
            let y = 1 - (box.midY + box.height * 0.15)
            self.lock.lock()
            self.target = min(max(y, 0), 1)
            self.targetTime = CACurrentMediaTime()
            self.lock.unlock()
        }

        func score(_ r: CGRect, _ prev: CGFloat?) -> CGFloat {
            var s = r.width * r.height
            if let prev { s -= abs((1 - r.midY) - prev) * 0.05 }
            return s
        }
    }

    /// Último alvo visto há pouco (some depois de 1,5 s sem ver ninguém: a faixa fica parada).
    func currentTarget() -> CGFloat? {
        lock.lock(); defer { lock.unlock() }
        guard let target, CACurrentMediaTime() - targetTime < 1.5 else { return nil }
        return target
    }

    func reset() {
        lock.lock(); target = nil; lock.unlock()
    }
}
