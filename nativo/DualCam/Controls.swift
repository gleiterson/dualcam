import SwiftUI
import UIKit

extension Color {
    static let dcAmber = Color(red: 1.0, green: 0.69, blue: 0.125)
    static let dcCyan = Color(red: 0.353, green: 0.784, blue: 0.98)
    static let dcRec = Color(red: 1.0, green: 0.231, blue: 0.188)
    static let dcFocus = Color(red: 1.0, green: 0.839, blue: 0.039)
    static let dcGreen = Color(red: 0.188, green: 0.82, blue: 0.345)
    static let dcPanel = Color(red: 0.078, green: 0.078, blue: 0.086)
}

/// Fundo "vidro" escuro dos botões sobre o preview.
struct Glass: ViewModifier {
    var radius: CGFloat = 999
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .environment(\.colorScheme, .dark)
    }
}

extension View {
    func glass(radius: CGFloat = 999) -> some View { modifier(Glass(radius: radius)) }
}

// MARK: - Botão de gravar

struct RecordButton: View {
    let isRecording: Bool
    let isPhoto: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(.white, lineWidth: 4)
                    .frame(width: 78, height: 78)
                RoundedRectangle(cornerRadius: isRecording ? 7 : 32, style: .continuous)
                    .fill(isPhoto ? Color.white : Color.dcRec)
                    .frame(width: isRecording ? 30 : 64, height: isRecording ? 30 : 64)
            }
            .animation(.easeInOut(duration: 0.2), value: isRecording)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Parar" : (isPhoto ? "Tirar foto" : "Gravar"))
    }
}

// MARK: - Botão redondo

struct RoundIconButton: View {
    let systemName: String
    var size: CGFloat = 50
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(active ? Color.dcFocus : Color.white)
                .frame(width: size, height: size)
                .glass()
                .frame(width: max(size, 44), height: max(size, 44))   // área de toque mínima da Apple
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Zoom

struct ZoomPills: View {
    /// ".5" → "0,5" (o VoiceOver lia "ponto cinco").
    static func spoken(_ label: String) -> String {
        label.hasPrefix(".") ? "0," + label.dropFirst() : label.replacingOccurrences(of: ".", with: ",")
    }
    let stops: [ZoomStop]
    /// Zoom atual em "x" (0.5, 1, 2, 3.4...), como no app Câmera.
    let multiplier: CGFloat
    var orientation: HoldOrientation = .portrait
    let onSelect: (ZoomStop) -> Void

    /// Deitado, a fileira vira uma coluna para quem segura: o maior zoom fica em cima.
    private var ordered: [ZoomStop] {
        orientation == .landscapeRight || orientation == .upsideDown ? stops.reversed() : stops
    }

    /// O botão aceso é o maior que não passa do zoom atual; ele mostra o valor real (ex.: 3.4×).
    private var activeLabel: String? {
        stops.last(where: { $0.multiplier <= multiplier + 0.01 })?.label ?? stops.first?.label
    }

    private static func text(_ m: CGFloat) -> String {
        if abs(m - 0.5) < 0.01 { return ".5" }
        if abs(m - m.rounded()) < 0.05 { return String(Int(m.rounded())) }
        return String(format: "%.1f", m)
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ordered) { stop in
                let on = stop.label == activeLabel
                Button {
                    onSelect(stop)
                } label: {
                    Text(on ? "\(Self.text(multiplier))×" : stop.label)
                        .font(.system(size: on ? 13 : 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(on ? Color.dcFocus : Color.white)
                        .followsDevice(orientation)
                        .frame(width: on ? 42 : 32, height: on ? 42 : 32)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .frame(width: 44, height: 44)          // área de toque maior
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(Self.spoken(stop.label))×")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .glass()
    }
}

// MARK: - Modos

struct ModePicker: View {
    let mode: CaptureMode
    var locked: Set<CaptureMode> = []
    let onSelect: (CaptureMode) -> Void

    var body: some View {
        // Cada modo ocupa uma faixa inteira (largura igual, 44 pt de altura):
        // tocar perto do nome já conta, sem cair no foco da câmera.
        HStack(spacing: 0) {
            ForEach(CaptureMode.allCases) { m in
                Button {
                    onSelect(m)
                } label: {
                    HStack(spacing: 4) {
                        if locked.contains(m) {
                            Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold))
                        }
                        Text(m.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(0.6)
                    }
                    .foregroundStyle(m == mode ? Color.dcAmber : Color.white.opacity(locked.contains(m) ? 0.45 : 0.75))
                    // Além da cor, um ponto embaixo do modo ativo (não depende só da cor).
                    .overlay(alignment: .bottom) {
                        if m == mode {
                            Circle().fill(Color.dcAmber).frame(width: 4, height: 4).offset(y: 9)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(locked.contains(m) ? "\(m.rawValue), bloqueado no modo grátis" : m.rawValue)
                .accessibilityAddTraits(m == mode ? .isSelected : [])
            }
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - Medidor de áudio

struct AudioMeter: View {
    @ObservedObject var feed: AudioFeed
    let on: Bool
    private var level: Float { on ? feed.level : 0 }

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<6, id: \.self) { i in
                let active = level > Float(i) / 6.0
                Capsule()
                    .fill(active ? color(i) : Color.white.opacity(0.3))
                    .frame(width: 4, height: active ? heights[i] : 4)
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glass()
        .animation(.linear(duration: 0.08), value: level)
    }

    private let heights: [CGFloat] = [8, 12, 16, 18, 14, 10]

    private func color(_ i: Int) -> Color {
        i >= 5 ? .dcRec : (i >= 4 ? .dcFocus : .dcGreen)
    }
}

// MARK: - Histograma

struct HistogramView: View {
    @ObservedObject var feed: AnalysisFeed

    var body: some View {
        if !feed.histogram.isEmpty { chart(feed.histogram) }
    }

    private func chart(_ bins: [Float]) -> some View {
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(Array(bins.enumerated()), id: \.offset) { _, v in
                Rectangle()
                    .fill(Color.white.opacity(0.8))
                    .frame(height: max(1, CGFloat(v) * 46))
            }
        }
        .frame(width: 112, height: 46, alignment: .bottom)
        .padding(7)
        .glass(radius: 10)
    }
}

// MARK: - Atalhos à direita

private struct TileOrientationKey: EnvironmentKey {
    static let defaultValue: HoldOrientation = .portrait
}

extension EnvironmentValues {
    /// Orientação usada pelos atalhos para girar o texto junto com o aparelho.
    var tileOrientation: HoldOrientation {
        get { self[TileOrientationKey.self] }
        set { self[TileOrientationKey.self] = newValue }
    }
}

struct ShortcutTile: View {
    let title: String
    let value: String
    var active = false
    /// Toque longo (ex.: AE/AF trava segurando, como na Câmera do iPhone).
    var onLongPress: (() -> Void)? = nil
    let action: () -> Void
    @Environment(\.tileOrientation) private var orientation

    @State private var pressStart: Date?
    @State private var longTask: Task<Void, Never>?
    @State private var longFired = false

    var body: some View {
        if let onLongPress {
            // Toque e toque longo num único gesto (o botão do sistema engolia o toque longo):
            // encostou → conta 0,5 s; se o dedo continuar, é toque longo; se soltar antes, é toque.
            label
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { _ in
                            guard pressStart == nil else { return }
                            pressStart = Date()
                            longFired = false
                            longTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(500))
                                guard !Task.isCancelled, pressStart != nil else { return }
                                longFired = true
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onLongPress()
                            }
                        }
                        .onEnded { _ in
                            longTask?.cancel()
                            longTask = nil
                            pressStart = nil
                            if !longFired { action() }
                            longFired = false
                        }
                )
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Toque e segure para travar")
                .accessibilityAction(named: "Travar") { onLongPress() }
                .accessibilityAction { action() }
        } else {
            Button(action: action) { label }
                .buttonStyle(.plain)
        }
    }

    private var label: some View {
        Group {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                Text(value)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(active ? Color.dcFocus : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: 54, height: 46)
            .followsDevice(orientation)
            .glass(radius: 12)
        }
    }
}

// MARK: - Texto que acompanha o tamanho de fonte do iPhone

extension Font {
    /// Fonte do sistema que cresce com o tamanho de texto escolhido no iPhone (Ajustes ›
    /// Tela e Brilho › Tamanho do Texto), com limite para não quebrar o layout.
    static func scaled(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default,
                       maxFactor: CGFloat = 1.5) -> Font {
        let value = min(UIFontMetrics.default.scaledValue(for: size), size * maxFactor)
        return .system(size: value, weight: weight, design: design)
    }
}

// MARK: - Aviso flutuante

struct Toast: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glass()
    }
}

func timeText(_ t: TimeInterval) -> String {
    let s = Int(t)
    return String(format: "%02d:%02d", s / 60, s % 60)
}

// MARK: - Escolha em barra (substitui o segmentado do sistema nos Ajustes)

/// Barra de opções feita em SwiftUI. O segmentado do sistema, dentro de uma lista que muda de
/// altura no mesmo toque (textos de ajuda), às vezes "devolvia" a escolha anterior.
struct ChoiceBar<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Text(title(option))
                    .font(.system(size: 14, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(on ? Color(.systemBackground) : Color.clear)
                            .shadow(color: .black.opacity(on ? 0.15 : 0), radius: 2, y: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard option != selection else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        selection = option
                    }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(.tertiarySystemFill)))
        .accessibilityElement(children: .contain)
    }
}
