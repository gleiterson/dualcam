import SwiftUI

/// Tela de diagnóstico. Use o botão de compartilhar para mandar o log quando algo der errado.
struct LogView: View {
    @ObservedObject private var appLog = AppLog.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(appLog.lines.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .navigationTitle("Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fechar") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: appLog.fileURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button {
                        appLog.clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
    }
}
