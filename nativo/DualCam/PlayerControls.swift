import AVFoundation
import SwiftUI

/// Estado do player para os controles do app: tocando ou parado, tempo e posição. Usar na fila principal.
/// Só a barra e o símbolo de play observam este objeto: o tempo não redesenha a tela inteira.
final class PlayerClock: ObservableObject {
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var playing = false

    private var player: AVPlayer?
    private var token: Any?
    private var watch: NSKeyValueObservation?
    private var target: Double?
    private var seeking = false
    private var resumeAfterScrub = false

    func attach(_ player: AVPlayer, duration: Double) {
        detach()
        self.player = player
        self.duration = duration.isFinite ? max(duration, 0) : 0
        token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            guard let self, !self.seeking, t.isNumeric else { return }
            self.time = min(max(t.seconds, 0), self.duration)
        }
        watch = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let on = player.timeControlStatus != .paused
            DispatchQueue.main.async { self?.playing = on }
        }
    }

    private func detach() {
        if let token { player?.removeTimeObserver(token) }
        token = nil
        watch = nil
        player = nil
    }

    deinit { detach() }

    func toggle() { playing ? player?.pause() : play() }

    /// No fim do vídeo, começa de novo.
    func play() {
        guard let player else { return }
        if time >= duration - 0.05 { player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) }
        player.play()
    }

    /// Arrastando a linha do tempo: uma busca por vez, sempre indo para a posição mais recente do dedo.
    func seek(_ seconds: Double) {
        time = seconds
        target = seconds
        chase()
    }

    private func chase() {
        guard !seeking, let player, let goal = target else { return }
        seeking = true
        target = nil
        player.seek(to: CMTime(seconds: goal, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.seeking = false
                self?.chase()
            }
        }
    }

    func scrub(_ began: Bool) {
        if began {
            resumeAfterScrub = playing
            player?.pause()
        } else if resumeAfterScrub, time < duration - 0.05 {
            player?.play()
        }
    }
}

/// O vídeo sem os controles do iPhone (que somem sozinhos). Parado, mostra o play; tocar na imagem toca ou para.
struct PlayerScreen: View {
    let player: AVPlayer
    @ObservedObject var clock: PlayerClock

    var body: some View {
        PlayerSurface(player: player)
            .overlay {
                if !clock.playing {
                    Image(systemName: "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 2)       // o triângulo parece torto se ficar no centro exato
                        .frame(width: 68, height: 68)
                        .background(Circle().fill(.black.opacity(0.5)))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { clock.toggle() }
            .accessibilityElement()
            .accessibilityLabel(clock.playing ? "Pausar vídeo" : "Tocar vídeo")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { clock.toggle() }
    }
}

/// Play, tempo e linha do tempo.
struct PlayerBar: View {
    @ObservedObject var clock: PlayerClock

    var body: some View {
        HStack(spacing: 8) {
            Button { clock.toggle() } label: {
                Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(clock.playing ? "Pausar" : "Tocar")
            Slider(value: Binding(get: { clock.time }, set: { clock.seek($0) }), in: 0...max(clock.duration, 0.1)) { clock.scrub($0) }
                .tint(.white)
                .accessibilityLabel("Posição no vídeo")
            Text("\(Self.text(clock.time)) / \(Self.text(clock.duration))")
                .font(.scaled(12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
        }
    }

    private static func text(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
