import SwiftUI

/// Introdução curta, só na primeira abertura: o que é o amarelo, o azul e os dois vídeos.
/// Também fica em Ajustes › Como funciona.
struct OnboardingView: View {
    var onDone: () -> Void
    @State private var page = 0

    private let pages: [(icon: String?, title: String, text: String)] = [
        (nil, "Um take. Dois vídeos.",
         "Cada gravação gera um vídeo vertical e um horizontal da mesma cena, prontos no álbum FlowTake."),
        ("frames", "Amarelo e azul",
         "Em pé, a moldura amarela é o 9:16, para Reels, TikTok e Shorts. A faixa azul é o 16:9, para o YouTube. Arraste a faixa azul para escolher o que entra no 16:9."),
        ("bookmark.fill", "Marque e corte depois",
         "Gravando, toque no botão de marca (ou aperte o volume +) nos momentos bons. No álbum, a tesoura transforma as marcas em clipes prontos para postar."),
    ]

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.059, blue: 0.071).ignoresSafeArea()
            VStack(spacing: 24) {
                TabView(selection: $page) {
                    ForEach(pages.indices, id: \.self) { i in
                        VStack(spacing: 22) {
                            Spacer(minLength: 0)
                            if pages[i].icon == "frames" {
                                FramesIcon().frame(height: 140)
                            } else if let icon = pages[i].icon {
                                Image(systemName: icon)
                                    .font(.scaled(54, weight: .semibold, maxFactor: 1.15))
                                    .foregroundStyle(i == 1 ? Color.dcCyan : Color.dcAmber)
                                    .frame(height: 140)
                                    .accessibilityHidden(true)
                            } else {
                                DualIllustration().frame(height: 140)
                            }
                            Text(pages[i].title)
                                .font(.title.bold())
                                .multilineTextAlignment(.center)
                            Text(pages[i].text)
                                .font(.body)
                                .foregroundStyle(Color(white: 0.75))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 32)
                        .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))

                Button {
                    if page < pages.count - 1 {
                        withAnimation { page += 1 }
                    } else {
                        onDone()
                    }
                } label: {
                    Text(page < pages.count - 1 ? "Continuar" : "Começar a gravar")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.dcAmber))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
        .overlay(alignment: .topTrailing) {
            if page < pages.count - 1 {
                Button("Pular") { onDone() }
                    .font(.scaled(16, weight: .semibold, maxFactor: 1.25))
                    .foregroundStyle(Color(white: 0.8))
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.horizontal, 16)
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Como o visor: moldura amarela (9:16) com a faixa azul (16:9) dentro.
struct FramesIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.dcAmber, lineWidth: 5)
                .frame(width: 76, height: 135)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.dcCyan.opacity(0.25))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.dcCyan, lineWidth: 4))
                .frame(width: 66, height: 37)
        }
        .accessibilityHidden(true)
    }
}
