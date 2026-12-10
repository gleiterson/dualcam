import SwiftUI

/// Desenha as molduras 9:16 (amarela) e 16:9 (azul) por cima do preview.
/// Arraste para cima/baixo para mover o recorte 16:9. Toque para focar.
struct FrameOverlay: View {
    let layout: CropLayout
    @Binding var pan: CGFloat
    let onFocus: (CGPoint) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let vRect = scaled(layout.displayRect(for: layout.verticalRect()), to: size)
            let hRect = scaled(layout.displayRect(for: layout.horizontalRect(pan: pan)), to: size)

            ZStack(alignment: .topLeading) {
                // Escurece o que fica fora do 16:9
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addRect(hRect)
                }
                .fill(Color.black.opacity(0.35), style: FillStyle(eoFill: true))

                frameBox(vRect, color: .yellow, label: "9:16 · \(layout.verticalSourceText)")
                frameBox(hRect, color: .cyan, label: "16:9 · \(layout.horizontalSourceText)")
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard size.height > 0 else { return }
                        pan = layout.pan(forDisplayCenterY: value.location.y / size.height)
                    }
            )
            .onTapGesture(coordinateSpace: .local) { location in
                guard size.width > 0, size.height > 0 else { return }
                let p = CGPoint(x: location.x / size.width, y: location.y / size.height)
                onFocus(layout.devicePoint(forDisplayPoint: p))
            }
        }
    }

    private func scaled(_ r: CGRect, to s: CGSize) -> CGRect {
        CGRect(x: r.minX * s.width, y: r.minY * s.height, width: r.width * s.width, height: r.height * s.height)
    }

    private func frameBox(_ r: CGRect, color: Color, label: String) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(color, lineWidth: 2)
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(color.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                .padding(6)
        }
        .frame(width: max(r.width, 1), height: max(r.height, 1))
        .offset(x: r.minX, y: r.minY)
        .allowsHitTesting(false)
    }
}
