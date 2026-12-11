import AppIntents
import SwiftUI

/// Pedido que chega de fora do app (Botão de Ação, Atalhos, Siri, Spotlight).
@MainActor
final class LaunchAction: ObservableObject {
    static let shared = LaunchAction()
    enum Kind { case record }
    @Published var pending: Kind?
}

/// "Gravar com o FlowTake": abre o app e já começa a gravar no modo escolhido.
/// Aparece no app Atalhos, no Botão de Ação (Ajustes › Botão de Ação › Atalho), na Siri e no Spotlight.
struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Gravar com o FlowTake"
    static let description = IntentDescription("Abre o FlowTake e começa a gravar na hora, no modo que estiver escolhido.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchAction.shared.pending = .record
        return .result()
    }
}

struct FlowTakeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Gravar com o \(.applicationName)",
                "Começar a gravar no \(.applicationName)",
                "Gravar vídeo no \(.applicationName)"
            ],
            shortTitle: "Gravar agora",
            systemImageName: "record.circle"
        )
    }
}
