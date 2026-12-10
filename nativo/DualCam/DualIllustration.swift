import SwiftUI

/// Desenho do paywall: uma gravação vira dois vídeos (9:16 e 16:9) da mesma cena.
struct DualIllustration: View {
    var amber = Color(red: 1.0, green: 0.69, blue: 0.125)
    var cyan = Color(red: 0.353, green: 0.784, blue: 0.98)

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color(red: 0.93, green: 0.27, blue: 0.22)).frame(width: 34, height: 34)
                    Circle().stroke(Color.white, lineWidth: 3).frame(width: 44, height: 44)
                }
                Text("1 take")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.6))
            card(width: 74, height: 132, color: amber, label: "9:16")
            card(width: 132, height: 74, color: cyan, label: "16:9")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Uma gravação gera um vídeo 9:16 e um 16:9")
    }

    private func card(width: CGFloat, height: CGFloat, color: Color, label: String) -> some View {
        VStack(spacing: 6) {
            Scene()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(color, lineWidth: 2.5))
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
        }
    }

    /// Paisagem simples (céu, sol, montanhas e uma pessoa no centro) que se ajusta ao recorte.
    private struct Scene: View {
        var body: some View {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let side = max(w, h)   // a cena é quadrada e cortada pelo cartão, como no app
                ZStack {
                    LinearGradient(colors: [Color(red: 0.25, green: 0.42, blue: 0.78),
                                            Color(red: 0.98, green: 0.62, blue: 0.40)],
                                   startPoint: .top, endPoint: .bottom)
                    Circle()
                        .fill(Color(red: 1.0, green: 0.86, blue: 0.45))
                        .frame(width: side * 0.16)
                        .position(x: side * 0.70, y: side * 0.40)
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: side * 0.70))
                        p.addLine(to: CGPoint(x: side * 0.25, y: side * 0.50))
                        p.addLine(to: CGPoint(x: side * 0.45, y: side * 0.64))
                        p.addLine(to: CGPoint(x: side * 0.68, y: side * 0.46))
                        p.addLine(to: CGPoint(x: side, y: side * 0.68))
                        p.addLine(to: CGPoint(x: side, y: side))
                        p.addLine(to: CGPoint(x: 0, y: side))
                        p.closeSubpath()
                    }
                    .fill(Color(red: 0.32, green: 0.20, blue: 0.24))
                    // pessoa
                    VStack(spacing: side * 0.01) {
                        Circle().fill(Color.black.opacity(0.85)).frame(width: side * 0.07)
                        Capsule().fill(Color.black.opacity(0.85)).frame(width: side * 0.09, height: side * 0.17)
                    }
                    .position(x: side * 0.5, y: side * 0.66)
                }
                .frame(width: side, height: side)
                .position(x: w / 2, y: h / 2)
            }
        }
    }
}
