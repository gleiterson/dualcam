import SwiftUI

/// Tudo o que fica por cima da imagem da câmera: escurecimento, molduras, grade, zebra,
/// nível e marcador de foco. Arraste na vertical para mover a faixa; toque para focar.
///
/// Em pé: a imagem inteira é o 9:16 e a faixa azul é o 16:9.
/// Deitado: a imagem inteira é o 16:9 (nítido) e a faixa é o 9:16.
struct ViewfinderOverlay: View {
    let layout: CropLayout
    @Binding var pan: CGFloat
    let mode: CaptureMode
    let resolution: OutputResolution
    let orientation: HoldOrientation
    let isRecording: Bool
    let bandLocked: Bool
    let showGrid: Bool
    var showLabels: Bool = true
    var socialGuide: SocialGuide = .off
    var autoFrame = false
    /// Zebra e nível mudam muitas vezes por segundo: cada um redesenha só a própria camada. nil = desligado.
    let zebra: AnalysisFeed?
    let level: LevelFeed?
    let mirrored: Bool
    let onFocus: (CGPoint) -> Void
    /// Pinça: escala desde o início do gesto; `true` quando termina.
    var onPinch: ((CGFloat, Bool) -> Void)? = nil
    var onPanEnded: (() -> Void)?
    /// Toque longo parado num ponto: trava AE/AF ali (como na Câmera do iPhone).
    var onLockFocus: ((CGPoint) -> Void)? = nil
    var aeafLocked = false

    @State private var dragStartPan: CGFloat?
    @State private var focusPoint: CGPoint?
    @State private var focusToken = 0
    @State private var pinching = false
    @State private var holdTask: Task<Void, Never>?
    @State private var holdStart: CGPoint?
    @State private var holdFiredAt: Date = .distantPast
    /// Onde o AE/AF foi travado (0...1), para deixar o quadrado marcado enquanto durar.
    @State private var lockPoint: CGPoint?

    private var landscape: Bool { orientation.isLandscape }
    /// O quadro inteiro entra na gravação?
    private var showFrame: Bool { landscape ? mode.recordsHorizontal : mode.recordsVertical }
    /// A faixa entra na gravação?
    private var showBand: Bool { landscape ? mode.recordsVertical : mode.recordsHorizontal }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let fRect = scaled(layout.displayRect(for: layout.frameRect()), to: size)
            let bRect = scaled(layout.displayRect(for: layout.bandRect(pan: pan)), to: size)

            ZStack(alignment: .topLeading) {
                if let zebra { ZebraLayer(feed: zebra, size: size, mirrored: mirrored) }

                dims(size: size, frame: showFrame ? fRect : nil, band: showBand ? bRect : nil)

                if showGrid { grid(size: size) }

                // Guia das redes: só no recorte 9:16 (o quadro em pé ou a faixa com o celular deitado).
                if socialGuide != .off, let vertical = landscape ? (showBand ? bRect : nil) : (showFrame ? fRect : nil) {
                    guide(in: vertical)
                }

                if showFrame {
                    frameBox(fRect, in: size, color: isRecording ? .dcRec : .dcAmber, lineWidth: 3)
                    if showLabels {
                        chip(frameLabel, color: .dcAmber)
                            .followsDevice(orientation)
                            .position(frameChipPosition(fRect, in: size))
                    }
                }
                if showBand {
                    frameBox(bRect, in: size, color: .dcCyan, lineWidth: 2.5)
                    if showLabels {
                        chip(bandLabel, color: .dcCyan)
                            .followsDevice(orientation)
                            .position(bandChipPosition(bRect, frame: showFrame ? fRect : nil, in: size))
                    }
                    if !bandLocked {
                        bandHandle
                            .position(x: bRect.midX, y: bRect.maxY)
                    }
                }

                if let level { LevelLine(feed: level, orientation: orientation, size: size) }

                if let p = focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.dcFocus, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(p)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if aeafLocked, let lp = lockPoint {
                    // Como no iPhone: o quadrado fica mais apagado no ponto travado.
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.dcFocus.opacity(0.5), lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(x: lp.x * size.width, y: lp.y * size.height)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .top) {
                if aeafLocked {
                    Text("BLOQUEIO AE/AF")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.dcFocus))
                        .padding(.top, 64)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Exposição e foco travados")
                }
            }
            .onChange(of: aeafLocked) { _, locked in
                if !locked { withAnimation { lockPoint = nil } }
            }
            .contentShape(Rectangle())
            .gesture(
                // A faixa anda junto com o dedo (não pula para onde ele encostou);
                // gravando, pede um arrasto mais longo para um toque de foco não virar salto.
                DragGesture(minimumDistance: isRecording ? 16 : 8)
                    .onChanged { value in
                        guard canPan, !pinching, size.height > 0 else { return }
                        let start = dragStartPan ?? pan
                        if dragStartPan == nil { dragStartPan = start }
                        let delta = layout.panDelta(forDisplayDY: value.translation.height / size.height)
                        pan = min(max(start + delta, 0), 1)
                    }
                    .onEnded { _ in
                        if dragStartPan != nil { onPanEnded?() }
                        dragStartPan = nil
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in pinching = true; onPinch?(value.magnification, false) }
                    .onEnded { value in onPinch?(value.magnification, true); pinching = false }
            )
            .simultaneousGesture(
                // Toque longo: o dedo parado ~0,6 s no mesmo ponto trava AE/AF ali.
                // Se o dedo andar (arrasto da faixa) ou houver pinça, não trava.
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if holdStart == nil {
                            holdStart = value.startLocation
                            let point = value.startLocation
                            holdTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(600))
                                guard !Task.isCancelled, holdStart != nil, !pinching,
                                      size.width > 0, size.height > 0 else { return }
                                holdFiredAt = Date()
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                lockPoint = CGPoint(x: point.x / size.width, y: point.y / size.height)
                                showFocus(at: point, locked: true)
                                onLockFocus?(CGPoint(x: point.x / size.width, y: point.y / size.height))
                            }
                        } else if hypot(value.translation.width, value.translation.height) > 10 {
                            holdTask?.cancel()
                        }
                    }
                    .onEnded { _ in
                        holdTask?.cancel()
                        holdTask = nil
                        holdStart = nil
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard size.width > 0, size.height > 0 else { return }
                        // O soltar de um toque longo não pode virar um toque (destravaria).
                        guard Date().timeIntervalSince(holdFiredAt) > 1 else { return }
                        let loc = value.location
                        showFocus(at: loc)
                        onFocus(CGPoint(x: loc.x / size.width, y: loc.y / size.height))
                    }
            )
        }
    }

    private var canPan: Bool { !bandLocked && showBand }

    // MARK: Etiquetas

    private var frameLabel: String {
        let s = layout.storedFrameSize(resolution)
        let w = Int(s.width), h = Int(s.height)
        return landscape ? "16:9 · \(h)×\(w)" : "9:16 · \(w)×\(h)"
    }

    private var bandLabel: String {
        let s = layout.storedBandSize(resolution)
        let w = Int(s.width), h = Int(s.height)
        return landscape ? "9:16 · \(h)×\(w)" : "16:9 · \(w)×\(h)"
    }

    /// Etiqueta do quadro: no canto que fica "em cima à esquerda" para quem segura o celular,
    /// abaixo da barra de cima, longe dos modos e do botão de gravar.
    /// Deitado, as duas etiquetas ficam na borda esquerda da tela, encostadas na moldura
    /// (a direita tem os atalhos EV/WB/PRO e a miniatura).
    private static let edgeInset: CGFloat = 13

    private func frameChipPosition(_ r: CGRect, in size: CGSize) -> CGPoint {
        switch orientation {
        case .portrait: return CGPoint(x: r.minX + 62, y: r.minY + 74)
        case .upsideDown: return CGPoint(x: r.maxX - 62, y: r.maxY - 220)
        case .landscapeLeft: return CGPoint(x: r.minX + Self.edgeInset, y: r.minY + 150)
        case .landscapeRight: return CGPoint(x: r.minX + Self.edgeInset, y: r.maxY - 270)
        }
    }

    private func bandChipPosition(_ r: CGRect, frame: CGRect?, in size: CGSize) -> CGPoint {
        switch orientation {
        case .portrait, .upsideDown: return CGPoint(x: r.minX + 62, y: r.minY + 16)
        case .landscapeLeft, .landscapeRight:
            var y = r.midY
            // Não deixa a etiqueta azul em cima da amarela quando a faixa vai para a ponta.
            if let frame {
                let other = frameChipPosition(frame, in: size).y
                if abs(y - other) < 130 {
                    let below = other + 130, above = other - 130
                    y = (below <= r.maxY - 50) ? below : max(above, r.minY + 50)
                }
            }
            return CGPoint(x: r.minX + Self.edgeInset, y: y)
        }
    }

    private func guide(in r: CGRect) -> some View {
        let zones = socialGuide.zones.map { SocialGuide.screenRect($0, in: r, orientation: orientation) }
        let caption = zones.last ?? .zero
        return ZStack(alignment: .topLeading) {
            ForEach(Array(zones.enumerated()), id: \.offset) { _, z in
                Rectangle()
                    .fill(Color.black.opacity(0.32))
                    .overlay(Rectangle().strokeBorder(Color.white.opacity(0.55),
                                                      style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    .frame(width: z.width, height: z.height)
                    .offset(x: z.minX, y: z.minY)
            }
            Text("Legenda \(socialGuide.rawValue)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.8))
                .fixedSize()
                .followsDevice(orientation)
                .position(x: caption.midX, y: caption.midY)
        }
        .allowsHitTesting(false)
    }

    private func showFocus(at p: CGPoint, locked: Bool = false) {
        focusToken += 1
        let token = focusToken
        withAnimation(.easeOut(duration: 0.15)) { focusPoint = p }
        DispatchQueue.main.asyncAfter(deadline: .now() + (locked ? 2.0 : 1.2)) {
            if token == focusToken { withAnimation { focusPoint = nil } }
        }
    }

    private func scaled(_ r: CGRect, to s: CGSize) -> CGRect {
        CGRect(x: r.minX * s.width, y: r.minY * s.height, width: r.width * s.width, height: r.height * s.height)
    }

    /// Escurece o que não entra em nenhum dos arquivos.
    private func dims(size: CGSize, frame: CGRect?, band: CGRect?) -> some View {
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.black.opacity(0.5)))
            context.blendMode = .destinationOut
            if let frame { context.fill(Path(frame), with: .color(.black)) }
            if let band { context.fill(Path(band), with: .color(.black)) }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func grid(size: CGSize) -> some View {
        Path { p in
            for i in 1...2 {
                let x = size.width * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                let y = size.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(Color.white.opacity(0.25), lineWidth: 0.7)
        .allowsHitTesting(false)
    }

    /// Moldura desenhada PARA DENTRO do recorte (nada fica fora da tela).
    /// Onde o recorte encosta na borda do visor, o canto acompanha o arredondado do visor.
    private func frameBox(_ r: CGRect, in size: CGSize, color: Color, lineWidth: CGFloat) -> some View {
        let edge: CGFloat = 1.5
        let touchesTop = r.minY <= edge, touchesBottom = r.maxY >= size.height - edge
        let touchesLeft = r.minX <= edge, touchesRight = r.maxX >= size.width - edge
        let big = Self.cornerRadius, small: CGFloat = 3
        let radii = RectangleCornerRadii(
            topLeading: touchesTop && touchesLeft ? big : small,
            bottomLeading: touchesBottom && touchesLeft ? big : small,
            bottomTrailing: touchesBottom && touchesRight ? big : small,
            topTrailing: touchesTop && touchesRight ? big : small)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
            .strokeBorder(color, lineWidth: lineWidth)
            .frame(width: max(r.width, 1), height: max(r.height, 1))
            .offset(x: r.minX, y: r.minY)
            .allowsHitTesting(false)
    }

    /// Mesmo raio dos cantos do visor (ContentView).
    static let cornerRadius: CGFloat = 18

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
            .allowsHitTesting(false)
    }

    private var bandHandle: some View {
        Image(systemName: autoFrame ? "person.fill.viewfinder" : "chevron.up.chevron.down")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.dcCyan)
            .frame(width: 44, height: 22)
            .background(Capsule().fill(Color.black.opacity(0.75)))
            .overlay(Capsule().stroke(Color.dcCyan, lineWidth: 1.5))
            .allowsHitTesting(false)
    }
}

private struct ZebraLayer: View {
    @ObservedObject var feed: AnalysisFeed
    let size: CGSize
    let mirrored: Bool

    var body: some View {
        if let zebra = feed.zebra {
            Image(decorative: zebra, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: size.width, height: size.height)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct LevelLine: View {
    @ObservedObject var feed: LevelFeed
    let orientation: HoldOrientation
    let size: CGSize

    var body: some View {
        if feed.isUpright {
            Rectangle()
                .fill(abs(feed.angle) < 0.0175 ? Color.dcGreen : Color.white.opacity(0.85))
                .frame(width: 130, height: 2)
                .rotationEffect(.radians(orientation.uiAngle.radians - feed.angle))
                .position(x: size.width / 2, y: size.height / 2)
                .allowsHitTesting(false)
        }
    }
}
