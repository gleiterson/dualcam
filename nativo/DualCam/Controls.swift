import SwiftUI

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
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Zoom

struct ZoomPills: View {
    let stops: [ZoomStop]
    let current: String
    let onSelect: (ZoomStop) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(stops) { stop in
                let on = stop.label == current
                Button {
                    onSelect(stop)
                } label: {
                    Text(on ? "\(stop.label)×" : stop.label)
                        .font(.system(size: on ? 13 : 12, weight: .bold))
                        .foregroundStyle(on ? Color.dcFocus : Color.white)
                        .frame(width: on ? 40 : 32, height: on ? 40 : 32)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glass()
    }
}

// MARK: - Modos

struct ModePicker: View {
    let mode: CaptureMode
    let onSelect: (CaptureMode) -> Void

    var body: some View {
        HStack(spacing: 22) {
            ForEach(CaptureMode.allCases) { m in
                Button {
                    onSelect(m)
                } label: {
                    Text(m.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(m == mode ? Color.dcAmber : Color.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Medidor de áudio

struct AudioMeter: View {
    let level: Float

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
    let bins: [Float]

    var body: some View {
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
    let action: () -> Void
    @Environment(\.tileOrientation) private var orientation

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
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
        .buttonStyle(.plain)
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
