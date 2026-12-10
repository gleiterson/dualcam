import SwiftUI

/// Tudo o que fica por cima da imagem da câmera: escurecimento, molduras, grade, zebra,
/// nível e marcador de foco. Arraste na vertical para mover o 16:9; toque para focar.
struct ViewfinderOverlay: View {
    let layout: CropLayout
    @Binding var pan: CGFloat
    let mode: CaptureMode
    let resolution: OutputResolution
    let isRecording: Bool
    let bandLocked: Bool
    let showGrid: Bool
    let zebra: CGImage?
    let showLevel: Bool
    let levelAngle: Double
    let mirrored: Bool
    let onFocus: (CGPoint) -> Void

    @State private var focusPoint: CGPoint?
    @State private var focusToken = 0

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let vRect = scaled(layout.displayRect(for: layout.verticalRect()), to: size)
            let hRect = scaled(layout.displayRect(for: layout.horizontalRect(pan: pan)), to: size)
            let showV = mode != .horizontal
            let showH = mode != .vertical

            ZStack(alignment: .topLeading) {
                if let zebra {
                    Image(decorative: zebra, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                        .allowsHitTesting(false)
                }

                dims(size: size, vRect: showV ? vRect : nil, hRect: showH ? hRect : nil)

                if showGrid { grid(size: size) }

                if showV {
                    frameBox(vRect, color: isRecording ? .dcRec : .dcAmber, lineWidth: 2.5)
                    chip("9:16 · \(resolution.shortSide)×\(resolution.longSide)", color: .dcAmber)
                        .position(x: vRect.midX, y: vRect.maxY - 22)
                }
                if showH {
                    frameBox(hRect, color: .dcCyan, lineWidth: 2)
                    chip("16:9 · \(resolution.longSide)×\(resolution.shortSide)", color: .dcCyan)
                        .fixedSize()
                        .padding(8)
                        .offset(x: hRect.minX, y: hRect.minY)
                    if !bandLocked {
                        bandHandle
                            .position(x: hRect.midX, y: hRect.maxY)
                    }
                }

                if showLevel {
                    let ok = abs(levelAngle) < 0.0175
                    Rectangle()
                        .fill(ok ? Color.dcGreen : Color.white.opacity(0.85))
                        .frame(width: 130, height: 2)
                        .rotationEffect(.radians(-levelAngle))
                        .position(x: size.width / 2, y: size.height / 2)
                        .allowsHitTesting(false)
                }

                if let p = focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.dcFocus, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(p)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard canPan, size.height > 0 else { return }
                        pan = layout.pan(forDisplayCenterY: value.location.y / size.height)
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard size.width > 0, size.height > 0 else { return }
                        let loc = value.location
                        showFocus(at: loc)
                        let p = CGPoint(x: loc.x / size.width, y: loc.y / size.height)
                        onFocus(layout.devicePoint(forDisplayPoint: p, mirrored: mirrored))
                    }
            )
        }
    }

    private var canPan: Bool { !bandLocked && mode != .vertical }

    private func showFocus(at p: CGPoint) {
        focusToken += 1
        let token = focusToken
        withAnimation(.easeOut(duration: 0.15)) { focusPoint = p }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if token == focusToken { withAnimation { focusPoint = nil } }
        }
    }

    private func scaled(_ r: CGRect, to s: CGSize) -> CGRect {
        CGRect(x: r.minX * s.width, y: r.minY * s.height, width: r.width * s.width, height: r.height * s.height)
    }

    /// Escurece o que não entra em nenhum dos arquivos.
    private func dims(size: CGSize, vRect: CGRect?, hRect: CGRect?) -> some View {
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.black.opacity(0.5)))
            context.blendMode = .destinationOut
            if let vRect { context.fill(Path(vRect), with: .color(.black)) }
            if let hRect { context.fill(Path(hRect), with: .color(.black)) }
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

    private func frameBox(_ r: CGRect, color: Color, lineWidth: CGFloat) -> some View {
        Rectangle()
            .stroke(color, lineWidth: lineWidth)
            .frame(width: max(r.width, 1), height: max(r.height, 1))
            .offset(x: r.minX, y: r.minY)
            .allowsHitTesting(false)
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color, in: RoundedRectangle(cornerRadius: 5))
            .allowsHitTesting(false)
    }

    private var bandHandle: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.dcCyan)
            .frame(width: 44, height: 22)
            .background(Capsule().fill(Color.black.opacity(0.75)))
            .overlay(Capsule().stroke(Color.dcCyan, lineWidth: 1.5))
            .allowsHitTesting(false)
    }
}
