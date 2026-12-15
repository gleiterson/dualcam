import Vision
import CoreImage
import CoreMedia
import QuartzCore

/// Filtro 1€ (Casiez, Roussel e Vogel, CHI 2012): suaviza muito quando a pessoa está parada
/// (tira o tremor da detecção) e quase nada quando ela se move rápido (não atrasa).
struct OneEuroFilter {
    var minCutoff: Double   // Hz: corte com a pessoa parada (menor = mais liso)
    var beta: Double        // quanto o corte sobe com a velocidade (maior = menos atraso)
    var dCutoff: Double = 1.0
    private(set) var value: Double?
    private(set) var speed: Double = 0   // unidades por segundo, já suavizada

    init(minCutoff: Double, beta: Double) { self.minCutoff = minCutoff; self.beta = beta }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    mutating func filter(_ x: Double, dt: Double) -> Double {
        guard let prev = value, dt > 0 else { value = x; speed = 0; return x }
        let rawSpeed = (x - prev) / dt
        speed += Self.alpha(dCutoff, dt) * (rawSpeed - speed)
        let cutoff = minCutoff + beta * abs(speed)
        let out = prev + Self.alpha(cutoff, dt) * (x - prev)
        value = out
        return out
    }

    mutating func reset() { value = nil; speed = 0 }
}

/// Câmera virtual que leva a faixa até o alvo, com mola criticamente amortecida.
/// Valores aprovados no aparelho (versão a5ca36e): não mudar junto com outra correção.
struct BandFollower {
    private var lastPTS: CMTime = .invalid
    private var velocity: CGFloat = 0        // pan/s
    private var moving = false
    private var hold: CGFloat = 0.5          // onde a faixa assentou

    /// Próxima posição da faixa. `goal` nil = ninguém à vista.
    mutating func step(_ current: CGFloat, goal: CGFloat?, at pts: CMTime) -> CGFloat {
        // Passo pelo tempo de captura: é ele que vira o tempo do vídeo. O relógio de chegada
        // oscila (a estabilização entrega em rajadas) e deixava o movimento irregular no arquivo.
        var dt = 1.0 / 30
        var gap = false
        if lastPTS.isValid, pts.isValid {
            let d = CMTimeGetSeconds(CMTimeSubtract(pts, lastPTS))
            if d > 0.25 || d <= 0 { gap = true } else { dt = d }
        } else { gap = true }
        lastPTS = pts
        if gap {
            // Recomeço (ligou, voltou do arrasto manual, trocou de câmera): parte do repouso.
            velocity = 0
            moving = false
            hold = current
        }

        var next: CGFloat
        if let goal {
            // Zona de conforto com histerese: parada, a faixa só sai quando a pessoa se afasta
            // de verdade; andando, segue até assentar e então para de vez (nada de ficar "nadando").
            if moving {
                if abs(goal - current) < 0.004 && abs(velocity) < 0.03 {
                    moving = false
                    hold = current
                }
            } else if abs(goal - current) > 0.02 {
                moving = true
            }
            next = Self.smoothDamp(current, to: moving ? goal : hold, velocity: &velocity,
                                   smoothTime: 0.2, maxSpeed: 2.5, dt: CGFloat(dt))
        } else {
            // Ninguém à vista: freia suave e fica parada.
            velocity *= CGFloat(exp(-dt / 0.12))
            if abs(velocity) < 0.002 { velocity = 0; hold = current; return current }
            next = current + velocity * CGFloat(dt)
            hold = next
        }
        if next <= 0 || next >= 1 { velocity = 0 }
        return min(max(next, 0), 1)
    }

    /// Mola criticamente amortecida (Game Programming Gems 4, o mesmo do SmoothDamp da Unity):
    /// chega ao alvo em ~`smoothTime`, sem passar dele e sem salto de velocidade.
    private static func smoothDamp(_ current: CGFloat, to target: CGFloat, velocity: inout CGFloat,
                                   smoothTime: CGFloat, maxSpeed: CGFloat, dt: CGFloat) -> CGFloat {
        let omega = 2 / max(smoothTime, 0.0001)
        let x = omega * dt
        let decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
        let maxChange = maxSpeed * smoothTime
        let change = min(max(current - target, -maxChange), maxChange)
        let goal = current - change
        let temp = (velocity + omega * change) * dt
        velocity = (velocity - omega * temp) * decay
        var out = goal + (change + temp) * decay
        if (target - current > 0) == (out > target) {   // não passa do alvo
            out = target
            velocity = 0
        }
        return out
    }
}

/// Enquadramento automático: acha a pessoa no quadro e diz para onde a faixa deve ir.
/// Tudo no aparelho (Vision), sem enviar nada para fora.
final class AutoFramer {
    private let queue = DispatchQueue(label: "flowtake.autoframe", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var lastRun: CFTimeInterval = 0
    /// Alvo: centro do rosto e topo da cabeça (0 = topo do quadro, 1 = base), já filtrados,
    /// a velocidade do rosto (quadro por segundo) e o instante de captura do quadro analisado.
    struct Target { var center: CGFloat; var headTop: CGFloat; var velocity: CGFloat; var time: CMTime }
    private var target: Target?          // protegido por `lock`

    // Só na `queue`.
    private var centerFilter = OneEuroFilter(minCutoff: 1.2, beta: 8)
    private var headFilter = OneEuroFilter(minCutoff: 1.2, beta: 8)
    private var lastDetection: CMTime = .invalid
    /// Diferença entre o rosto e a estimativa pelo corpo (aprendida quando os dois aparecem):
    /// quando o rosto some (virou de costas, borrou), o alvo não pula.
    private var bodyOffset: (center: CGFloat, headTop: CGFloat) = (0, 0)

    /// Manda um quadro para análise (no máximo ~20 por segundo, um por vez).
    /// `orientation`: como girar o quadro (sempre em pé) para a pessoa ficar de pé. Deitado, sem isso,
    /// o Vision recebe a pessoa de lado e perde ou erra o rosto. Em pé é `.up`: nada muda.
    func submit(_ image: CIImage, at pts: CMTime, orientation: CGImagePropertyOrientation = .up) {
        let now = CACurrentMediaTime()
        lock.lock()
        let skip = busy || now - lastRun < 0.05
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
            let handler = VNImageRequestHandler(ciImage: small, orientation: orientation, options: [:])
            do { try handler.perform([faces, bodies]) } catch {
                self.count(face: false, body: false, error: error)
                return
            }
            let sideways = orientation == .right || orientation == .left
            let previous = self.centerFilter.value.map { CGFloat($0) }
            let faceBoxes = (faces.results ?? []).map { Self.toPortrait($0.boundingBox, from: orientation) }
            let bodyBoxes = (bodies.results ?? []).map { Self.toPortrait($0.boundingBox, from: orientation) }
            self.count(face: !faceBoxes.isEmpty, body: !bodyBoxes.isEmpty, error: nil)

            // 1º: o rosto (mais preciso). 2º: a parte de cima do corpo (pessoa de costas ou longe).
            // O retângulo do rosto do Vision vai das sobrancelhas ao queixo: a testa e o cabelo
            // ficam acima dele.
            var raw: (center: CGFloat, headTop: CGFloat)?
            if let face = Self.best(faceBoxes, near: previous) {
                let top = 1 - face.maxY, bottom = 1 - face.minY
                let f = (center: (top + bottom) / 2, headTop: top - face.height * 0.3)
                raw = f
                // Corpo da mesma pessoa: aprende a diferença para usar quando o rosto sumir.
                if let body = bodyBoxes.first(where: {
                    sideways ? $0.contains(CGPoint(x: face.midX, y: face.midY))
                             : $0.minX <= face.midX && face.midX <= $0.maxX && $0.maxY >= face.midY
                }) {
                    let b = Self.bodyEstimate(body, sideways: sideways)
                    self.bodyOffset.center += (f.center - b.center - self.bodyOffset.center) * 0.2
                    self.bodyOffset.headTop += (f.headTop - b.headTop - self.bodyOffset.headTop) * 0.2
                }
            } else if let body = Self.best(bodyBoxes, near: previous) {
                let b = Self.bodyEstimate(body, sideways: sideways)
                raw = (b.center + self.bodyOffset.center, b.headTop + self.bodyOffset.headTop)
            }
            guard let raw else { return }

            // Tempo de captura (não de chegada): os quadros chegam em rajadas com a estabilização.
            var dt = 0.0
            if self.lastDetection.isValid, pts.isValid {
                dt = CMTimeGetSeconds(CMTimeSubtract(pts, self.lastDetection))
            }
            if !(dt > 0) || dt > 1.0 {
                // Primeira vez ou pessoa reencontrada: começa direto onde ela está.
                self.centerFilter.reset(); self.headFilter.reset()
                dt = 0
            }
            self.lastDetection = pts
            let c = self.centerFilter.filter(Double(min(max(raw.center, 0), 1)), dt: dt)
            let h = self.headFilter.filter(Double(min(max(raw.headTop, 0), 1)), dt: dt)
            self.lock.lock()
            self.target = Target(center: CGFloat(c), headTop: CGFloat(h),
                                 velocity: CGFloat(self.centerFilter.speed), time: pts)
            self.lock.unlock()
        }
    }

    /// Caixa do Vision (na imagem já de pé) → a mesma caixa no quadro em pé do app.
    static func toPortrait(_ r: CGRect, from orientation: CGImagePropertyOrientation) -> CGRect {
        switch orientation {
        case .right: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        case .left: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        default: return r
        }
    }

    // Contagem para o registro (Ajustes › Reportar problema); protegida por `lock`.
    private var tries = 0, faceHits = 0, bodyHits = 0
    private var lastError: String?

    private func count(face: Bool, body: Bool, error: Error?) {
        lock.lock()
        tries += 1
        if face { faceHits += 1 } else if body { bodyHits += 1 }
        if let error { lastError = error.localizedDescription }
        lock.unlock()
    }

    /// Resumo desde a última chamada: diz se o problema é não achar a pessoa ou não mover a faixa.
    func takeSummary() -> String {
        lock.lock(); defer { lock.unlock() }
        let center = target.map { String(format: "%.2f", Double($0.center)) } ?? "nenhum"
        let text = "\(tries) análises • rosto \(faceHits) • só corpo \(bodyHits) • alvo \(center)" + (lastError.map { " • ERRO \($0)" } ?? "")
        tries = 0; faceHits = 0; bodyHits = 0; lastError = nil
        return text
    }

    /// Estimativa do rosto pela caixa da parte de cima do corpo.
    /// Deitado, o eixo que interessa é o lado a lado: o meio do corpo já é o meio da pessoa.
    private static func bodyEstimate(_ body: CGRect, sideways: Bool) -> (center: CGFloat, headTop: CGFloat) {
        if sideways { return (1 - body.midY, 1 - body.maxY) }
        let headTop = 1 - body.maxY
        return (headTop + body.height * 0.15, headTop)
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

    /// Último alvo visto até 1 s antes do quadro `pts` (sem ninguém: a faixa freia e fica parada).
    func currentTarget(at pts: CMTime) -> Target? {
        lock.lock(); defer { lock.unlock() }
        guard let target else { return nil }
        if pts.isValid, target.time.isValid,
           CMTimeGetSeconds(CMTimeSubtract(pts, target.time)) > 1.0 { return nil }
        return target
    }

    func reset() {
        lock.lock(); target = nil; lock.unlock()
        queue.async {
            self.centerFilter.reset(); self.headFilter.reset()
            self.lastDetection = .invalid
            self.bodyOffset = (0, 0)
        }
    }
}
