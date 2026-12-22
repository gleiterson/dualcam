import SwiftUI
import CoreMotion
import CoreImage
import Combine

/// Como o celular está sendo segurado. A tela do app fica sempre em retrato
/// (como no app Câmera); só os ícones giram e os arquivos saem de pé.
enum HoldOrientation: Equatable {
    case portrait
    case landscapeLeft        // topo do celular apontando para a esquerda
    case landscapeRight       // topo do celular apontando para a direita
    case upsideDown

    var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }

    /// Quanto girar ícones e textos para ficarem de pé.
    var uiAngle: Angle {
        switch self {
        case .portrait: return .degrees(0)
        case .landscapeLeft: return .degrees(90)
        case .landscapeRight: return .degrees(-90)
        case .upsideDown: return .degrees(180)
        }
    }

    /// Rotação (radianos, sentido horário) a aplicar no quadro em pé (retrato) para o
    /// arquivo ficar de pé. Na câmera frontal o giro do aparelho aparece invertido.
    func fileAngle(front: Bool) -> CGFloat {
        switch self {
        case .portrait: return 0
        case .upsideDown: return .pi
        case .landscapeLeft: return front ? .pi / 2 : -.pi / 2
        case .landscapeRight: return front ? -.pi / 2 : .pi / 2
        }
    }

    var name: String {
        switch self {
        case .portrait: return "em pé"
        case .landscapeLeft: return "deitado (topo à esquerda)"
        case .landscapeRight: return "deitado (topo à direita)"
        case .upsideDown: return "de cabeça para baixo"
        }
    }
}

extension CGImagePropertyOrientation {
    /// Orientação equivalente a uma rotação horária em radianos (0, ±π/2, π).
    init(clockwise angle: CGFloat) {
        let quarter = Int((angle / (.pi / 2)).rounded())
        switch ((quarter % 4) + 4) % 4 {
        case 1: self = .right
        case 2: self = .down
        case 3: self = .left
        default: self = .up
        }
    }
}

/// Nível do horizonte. Muda até 30 vezes por segundo: fica num objeto próprio, visto só pela linha do nível,
/// para não redesenhar a tela inteira (E19).
final class LevelFeed: ObservableObject {
    @Published fileprivate(set) var angle: Double = 0      // radianos; 0 = celular reto em relação ao horizonte
    @Published fileprivate(set) var isUpright = true
    /// Outra tela cobre o visor: não precisa atualizar.
    var paused = false
}

/// Acelerômetro: nível e orientação do aparelho (funciona mesmo com a rotação travada).
final class MotionLevel: ObservableObject {
    let level = LevelFeed()
    private var smooth: Double = 0
    @Published var orientation: HoldOrientation = .portrait

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            self.updateOrientation(g)
            // O nível mede o quanto o lado "de cima" atual está fora do horizonte.
            let raw = atan2(g.x, -g.y)
            let a = self.normalize(raw - self.orientationOffset)
            if abs(a - self.smooth) > .pi / 2 { self.smooth = a } else { self.smooth = self.smooth * 0.7 + a * 0.3 }
            guard !self.level.paused else { return }
            let upright = abs(g.z) < 0.8
            if upright != self.level.isUpright { self.level.isUpright = upright }
            if abs(self.smooth - self.level.angle) > 0.001 { self.level.angle = self.smooth }
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    private var orientationOffset: Double {
        switch orientation {
        case .portrait: return 0
        case .landscapeLeft: return -.pi / 2
        case .landscapeRight: return .pi / 2
        case .upsideDown: return .pi
        }
    }

    private func normalize(_ a: Double) -> Double {
        var v = a
        while v > .pi { v -= 2 * .pi }
        while v < -.pi { v += 2 * .pi }
        return v
    }

    /// Com histerese, para não ficar trocando perto de 45°. Celular deitado na mesa mantém a última.
    private func updateOrientation(_ g: CMAcceleration) {
        guard abs(g.z) < 0.85 else { return }
        let ax = abs(g.x), ay = abs(g.y)
        let margin = 0.25
        var next = orientation
        if ax > ay + margin {
            next = g.x < 0 ? .landscapeLeft : .landscapeRight
        } else if ay > ax + margin {
            next = g.y < 0 ? .portrait : .upsideDown
        }
        if next != orientation {
            orientation = next
        }
    }
}

extension View {
    /// Gira o conteúdo para acompanhar o aparelho (com animação), como os ícones do app Câmera.
    func followsDevice(_ orientation: HoldOrientation) -> some View {
        rotationEffect(orientation.uiAngle)
            .animation(.spring(duration: 0.35), value: orientation)
    }
}
