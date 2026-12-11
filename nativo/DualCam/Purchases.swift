import Foundation
import StoreKit
import SwiftUI

/// Acesso ao FlowTake:
/// - Teste grátis de 3 dias (item gratuito da App Store, preso ao Apple ID: reinstalar não reinicia o teste).
/// - Acesso vitalício, pagamento único (R$ 99), com todas as atualizações.
/// - Códigos de oferta da Apple (100% ou 50%) liberam a mesma compra vitalícia.
/// Sem teste e sem compra, o app continua funcionando só no modo "Só 9:16".
///
/// Nos builds de teste instalados pelo Sideloadly (flag SIDELOAD) tudo fica liberado.
@MainActor
final class Purchases: ObservableObject {
    static let lifetimeID = "com.gleiterson.flowtake.vitalicio"
    static let trialID = "com.gleiterson.flowtake.teste3dias"
    static let trialDays = 3

    static let privacyURL = URL(string: "https://gleiterson.github.io/dualcam/flowtake/privacidade.html")!
    static let supportURL = URL(string: "https://gleiterson.github.io/dualcam/flowtake/suporte.html")!
    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    enum Access: Equatable {
        case full                 // comprou (ou resgatou código)
        case trial(ends: Date)    // teste em andamento
        case trialEnded           // teste usado e acabou
        case notStarted           // nunca testou nem comprou
    }

    @Published private(set) var access: Access
    @Published private(set) var lifetime: Product?
    @Published private(set) var trial: Product?
    @Published private(set) var loading = true
    @Published var busy = false
    @Published var message: String?

    static var isSideload: Bool {
        #if SIDELOAD
        return true
        #else
        return false
        #endif
    }

    private var updates: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    init() {
        #if SIDELOAD
        access = .full
        loading = false
        #else
        access = .notStarted
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh() }
        #endif
    }

    deinit { updates?.cancel(); expiry?.cancel() }

    // MARK: Regras

    var hasEverything: Bool {
        switch access {
        case .full, .trial: return true
        default: return false
        }
    }

    func allows(_ mode: CaptureMode) -> Bool { hasEverything || mode == .vertical }

    var lockedModes: Set<CaptureMode> {
        hasEverything ? [] : Set(CaptureMode.allCases.filter { $0 != .vertical })
    }

    var canStartTrial: Bool { access == .notStarted && trial != nil }

    var priceText: String { lifetime?.displayPrice ?? "R$ 99" }

    var statusText: String {
        if Self.isSideload { return "Versão de teste: tudo liberado" }
        switch access {
        case .full: return "Acesso vitalício liberado"
        case .trial(let ends):
            return "Teste grátis até \(ends.formatted(date: .abbreviated, time: .shortened))"
        case .trialEnded: return "Teste encerrado · modo grátis (só 9:16)"
        case .notStarted: return "Modo grátis (só 9:16)"
        }
    }

    // MARK: Loja

    func refresh() async {
        #if !SIDELOAD
        if lifetime == nil || trial == nil {
            do {
                let products = try await Product.products(for: [Self.lifetimeID, Self.trialID])
                lifetime = products.first { $0.id == Self.lifetimeID }
                trial = products.first { $0.id == Self.trialID }
            } catch {
                log("Loja: não carregou os produtos (\(error.localizedDescription))")
            }
        }

        var owned = false
        var trialStart: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil else { continue }
            if t.productID == Self.lifetimeID { owned = true }
            if t.productID == Self.trialID { trialStart = t.originalPurchaseDate }
        }

        if owned {
            access = .full
        } else if let start = trialStart {
            let ends = start.addingTimeInterval(TimeInterval(Self.trialDays * 24 * 3600))
            access = ends > Date() ? .trial(ends: ends) : .trialEnded
        } else {
            access = .notStarted
        }
        scheduleExpiry()
        loading = false
        #endif
    }

    /// Quando o teste acaba com o app aberto, atualiza na hora.
    private func scheduleExpiry() {
        expiry?.cancel()
        guard case .trial(let ends) = access else { return }
        expiry = Task { [weak self] in
            let seconds = max(ends.timeIntervalSinceNow, 1)
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func buyLifetime() async { if let lifetime { await buy(lifetime) } else { await retryLoad() } }

    func startTrial() async {
        if trial == nil { await refresh() }
        if let trial { await buy(trial) } else {
            message = "Não consegui falar com a App Store. Confira a internet e tente de novo."
        }
    }

    private func retryLoad() async {
        await refresh()
        if lifetime == nil { message = "Não consegui falar com a App Store. Confira a internet e tente de novo." }
    }

    private func buy(_ product: Product) async {
        busy = true
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                if case .verified(let t) = verification {
                    await t.finish()
                    await refresh()
                    message = product.id == Self.lifetimeID
                        ? "Obrigado! FlowTake liberado para sempre."
                        : "Teste grátis começou: tudo liberado por \(Self.trialDays) dias."
                } else {
                    message = "A compra não pôde ser confirmada pela Apple."
                }
            case .pending:
                message = "Compra aguardando aprovação. Assim que for aprovada, o app libera sozinho."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = "Não foi possível concluir: \(error.localizedDescription)"
        }
    }

    func restore() async {
        busy = true
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            message = access == .full ? "Compra restaurada." : "Nenhuma compra encontrada neste Apple ID."
        } catch {
            message = "Não foi possível restaurar: \(error.localizedDescription)"
        }
    }
}
