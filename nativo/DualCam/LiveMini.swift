import SwiftUI

/// Miniatura ao vivo do outro formato. Dá para arrastar: ela gruda no canto mais próximo
/// (em cima à direita, em cima à esquerda ou embaixo à esquerda) e o app lembra o lugar.
struct LiveMini: View {
    @ObservedObject var feed: MiniFeed
    let landscape: Bool
    let mirrored: Bool
    let area: CGSize

    @AppStorage("flowtake.miniCorner") private var cornerRaw = Corner.topTrailing.rawValue
    @State private var drag: CGSize = .zero
    @State private var dragging = false

    enum Corner: Int, CaseIterable {
        case topTrailing, topLeading, bottomLeading
    }

    private static let width: CGFloat = 128
    private static let margin: CGFloat = 12
    private static let topInset: CGFloat = 72      // abaixo da barra de cima
    private static let bottomInset: CGFloat = 250  // acima do zoom e dos modos

    var body: some View {
        ZStack {
            if let image = feed.image {
                let h = Self.width * CGFloat(image.height) / CGFloat(max(image.width, 1))
                let box = CGSize(width: Self.width, height: h + 18)
                let corner = Corner(rawValue: cornerRaw) ?? .topTrailing
                let base = center(of: corner, box: box)

                card(image, height: h)
                    .frame(width: box.width, height: box.height)
                    .scaleEffect(dragging ? 1.06 : 1)
                    .shadow(color: .black.opacity(dragging ? 0.5 : 0), radius: 8)
                    .position(x: base.x + drag.width, y: base.y + drag.height)
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                dragging = true
                                drag = value.translation
                            }
                            .onEnded { value in
                                let end = CGPoint(x: base.x + value.predictedEndTranslation.width,
                                                  y: base.y + value.predictedEndTranslation.height)
                                let nearest = Corner.allCases.min {
                                    distance(center(of: $0, box: box), end) < distance(center(of: $1, box: box), end)
                                } ?? corner
                                withAnimation(.spring(duration: 0.35)) {
                                    cornerRaw = nearest.rawValue
                                    drag = .zero
                                    dragging = false
                                }
                            }
                    )
                    .transition(.opacity)
            }
        }
        .frame(width: area.width, height: area.height)
    }

    private func card(_ image: CGImage, height: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: Self.width, height: height)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.dcCyan, lineWidth: 1.5))
            Text(landscape ? "saída 9:16 ao vivo" : "saída 16:9 ao vivo")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.8))
                .shadow(radius: 2)
        }
        .contentShape(Rectangle())
    }

    private func center(of corner: Corner, box: CGSize) -> CGPoint {
        let left = Self.margin + box.width / 2
        let right = area.width - Self.margin - box.width / 2
        let top = Self.topInset + box.height / 2
        let bottom = max(top, area.height - Self.bottomInset - box.height / 2)
        switch corner {
        case .topTrailing: return CGPoint(x: right, y: top)
        case .topLeading: return CGPoint(x: left, y: top)
        case .bottomLeading: return CGPoint(x: left, y: bottom)
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
