import SwiftUI
import StoreKit

/// Tela de acesso: teste grátis, compra vitalícia, código de convidado e restaurar.
/// A Apple pede que, antes do teste, fique claro quanto tempo dura, o que deixa de
/// funcionar no fim e quanto custa para continuar — tudo isso está nesta tela.
struct PaywallView: View {
    @ObservedObject var purchases: Purchases
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var redeemCode = false

    private let amber = Color(red: 1.0, green: 0.69, blue: 0.125)
    private let cyan = Color(red: 0.353, green: 0.784, blue: 0.98)

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.059, blue: 0.071).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 22) {
                    header
                    benefits
                    actions
                    fineprint
                }
                .padding(.horizontal, 24)
                .padding(.top, 36)
                .padding(.bottom, 24)
            }
            if purchases.busy {
                Color.black.opacity(0.4).ignoresSafeArea()
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.scaled(15, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .padding(14)
            .accessibilityLabel("Fechar")
        }
        .offerCodeRedemption(isPresented: $redeemCode) { _ in
            Task { await purchases.refresh() }
        }
        .alert("FlowTake", isPresented: Binding(get: { purchases.message != nil },
                                                set: { if !$0 { purchases.message = nil } })) {
            Button("OK") { if purchases.hasEverything { dismiss() } }
        } message: {
            Text(purchases.message ?? "")
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image("Logo")
                    .resizable()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                (Text("Flow").foregroundStyle(.white) + Text("Take").foregroundStyle(amber))
                    .font(.scaled(34, weight: .bold))
            }
            DualIllustration(amber: amber, cyan: cyan)
                .padding(.vertical, 6)
            Text("Um take. Dois formatos.")
                .font(.scaled(17, weight: .medium))
                .foregroundStyle(Color(white: 0.75))
            if case .trial(let ends) = purchases.access {
                Text("Seu teste vai até \(ends.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(amber)
            } else if purchases.access == .trialEnded {
                Text("Seu teste grátis terminou")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(amber)
            }
        }
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 14) {
            benefit("rectangle.split.2x1", cyan, "Dual: 9:16 e 16:9 no mesmo take")
            benefit("rectangle", cyan, "Só 16:9 em 4K, com o sensor inteiro")
            benefit("camera", amber, "Foto nos dois formatos")
            benefit("camera.filters", cyan, "Todas as LUTs, camadas e importação de .cube")
            benefit("arrow.triangle.2.circlepath", .white, "Todas as próximas versões incluídas")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.06)))
    }

    private func benefit(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.scaled(16, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(text).font(.scaled(15, weight: .medium)).foregroundStyle(.white)
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if purchases.access == .full {
                Label("Acesso vitalício liberado", systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(amber)
                    .frame(maxWidth: .infinity, minHeight: 54)
            } else {
                // Quem nunca testou vê primeiro o teste grátis (mesmo sem internet: o toque tenta
                // carregar a loja de novo); a compra fica como segunda opção.
                if purchases.access == .notStarted {
                    Button { Task { await purchases.startTrial() } } label: {
                        VStack(spacing: 2) {
                            Text("Testar grátis por \(Purchases.trialDays) dias")
                                .font(.scaled(17, weight: .bold))
                            Text("Sem cobrança e sem assinatura")
                                .font(.scaled(12, weight: .medium)).opacity(0.75)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 16).fill(amber))
                    }
                    .buttonStyle(.plain)

                    Button { Task { await purchases.buyLifetime() } } label: {
                        VStack(spacing: 2) {
                            Text("Liberar para sempre · \(purchases.priceText)")
                                .font(.scaled(16, weight: .semibold))
                            Text("Pagamento único")
                                .font(.scaled(12, weight: .medium)).opacity(0.7)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.35), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { Task { await purchases.buyLifetime() } } label: {
                        VStack(spacing: 2) {
                            Text("Liberar para sempre · \(purchases.priceText)")
                                .font(.scaled(17, weight: .bold))
                            Text("Pagamento único, sem assinatura")
                                .font(.scaled(12, weight: .medium)).opacity(0.75)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 16).fill(amber))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    smallButton("Tenho um código") { redeemCode = true }
                    smallButton("Restaurar compra") { Task { await purchases.restore() } }
                }

                if !purchases.hasEverything {
                    Button("Continuar só com o 9:16 grátis") { dismiss() }
                        .font(.scaled(15, weight: .medium))
                        .foregroundStyle(Color(white: 0.7))
                        .frame(minHeight: 44)
                }
            }
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.scaled(14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private var fineprint: some View {
        VStack(spacing: 10) {
            Text("O teste grátis dura \(Purchases.trialDays) dias e não cobra nada. Quando ele termina, Dual, Só 16:9, Foto, parte das LUTs, as camadas e a importação ficam bloqueados; o modo Só 9:16 continua grátis, com todos os ajustes e 3 LUTs. Para liberar tudo de novo: \(purchases.priceText), pagamento único, válido para o seu Apple ID, com todas as atualizações.")
            Text("Códigos de convidado são resgatados pela App Store em \"Tenho um código\".")
            HStack(spacing: 16) {
                Button("Privacidade") { openURL(Purchases.privacyURL) }
                Button("Termos de uso") { openURL(Purchases.termsURL) }
                Button("Suporte") { openURL(Purchases.supportURL) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(white: 0.8))
        }
        .font(.footnote)
        .foregroundStyle(Color(white: 0.6))
        .multilineTextAlignment(.center)
    }
}
