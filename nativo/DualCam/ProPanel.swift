import SwiftUI
import Darwin

enum ProTab: String, CaseIterable, Identifiable {
    case ev = "EV"
    case iso = "ISO"
    case shutter = "Obtur."
    case wb = "WB"
    case focus = "Foco"
    var id: String { rawValue }
}

/// Painel de controles manuais (abre por cima da parte de baixo do preview).
struct ProPanel: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject var store: SettingsStore
    @Binding var tab: ProTab
    let onClose: () -> Void

    private var tabs: [ProTab] {
        var list: [ProTab] = [.ev]
        if engine.caps.isoRange != nil { list.append(.iso) }
        if engine.caps.shutterRange != nil { list.append(.shutter) }
        if engine.caps.supportsWB { list.append(.wb) }
        if engine.caps.supportsLens { list.append(.focus) }
        return list
    }

    var body: some View {
        VStack(spacing: 14) {
            Capsule().fill(Color.white.opacity(0.3)).frame(width: 36, height: 5).padding(.top, 8)

            HStack {
                tabBar
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }

            valueRow
            ruler
            levelSwitch
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.dcPanel.opacity(0.96))
        )
        .onAppear {
            if !tabs.contains(tab) { tab = .ev }
        }
        .onChange(of: engine.caps) { _, _ in
            if !tabs.contains(tab) { withAnimation(.spring(duration: 0.3)) { tab = .ev } }
        }
    }

    // MARK: Abas

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { t in
                Button {
                    tab = t
                } label: {
                    Text(t.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(t == tab ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 9)
                                .fill(t == tab ? Color.dcAmber : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.08)))
        .animation(.spring(duration: 0.3), value: tabs)
        .animation(.spring(duration: 0.25), value: tab)
    }

    // MARK: Valor atual

    private var isAuto: Bool {
        switch tab {
        case .ev: return engine.manual.ev == 0 && engine.manual.exposureAuto
        case .iso, .shutter: return engine.manual.exposureAuto
        case .wb: return engine.manual.wbAuto
        case .focus: return engine.manual.focusAuto
        }
    }

    private var valueText: (String, String) {
        let m = engine.manual
        switch tab {
        case .ev: return (String(format: "%+.1f", m.ev), "EV")
        case .iso: return ("\(Int(m.iso))", "ISO")
        case .shutter: return (shutterText(m.shutter), "s")
        case .wb: return (m.wbAuto ? "Auto" : "\(Int(m.kelvin))", m.wbAuto ? "≈\(Int(m.kelvin / 100) * 100) K" : "K")
        case .focus: return (m.focusAuto ? "Auto" : String(format: "%.2f", m.lens), "")
        }
    }

    private var valueRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(valueText.0)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
            Text(valueText.1)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.8))
            Spacer()
            Button {
                setAuto()
            } label: {
                Text("Auto")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(isAuto ? Color.black : Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 32)
                    .background(Capsule().fill(isAuto ? Color.dcAmber : Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Régua

    private var ruler: some View {
        RulerSlider(position: position, labels: labels) { t in
            apply(t)
        }
        .frame(height: 56)
    }

    /// Posição atual (0...1) na régua.
    private var position: Double {
        let m = engine.manual, c = engine.caps
        switch tab {
        case .ev:
            return norm(Double(m.ev), Double(evRange.lowerBound), Double(evRange.upperBound))
        case .iso:
            guard let r = c.isoRange else { return 0.5 }
            return logNorm(Double(m.iso), Double(r.lowerBound), Double(r.upperBound))
        case .shutter:
            guard let r = c.shutterRange else { return 0.5 }
            return logNorm(m.shutter, r.lowerBound, r.upperBound)
        case .wb:
            return norm(Double(m.kelvin), 2500, 8000)
        case .focus:
            return Double(m.lens)
        }
    }

    private var evRange: ClosedRange<Float> {
        let r = engine.caps.evRange
        return max(r.lowerBound, -3)...min(r.upperBound, 3)
    }

    private var labels: [String] {
        let c = engine.caps
        let stops: [Double] = [0, 0.25, 0.5, 0.75, 1]
        switch tab {
        case .ev:
            let lo = Double(evRange.lowerBound), hi = Double(evRange.upperBound)
            return stops.map { String(format: "%+.0f", lo + (hi - lo) * $0) }
        case .iso:
            guard let r = c.isoRange else { return [] }
            return stops.map { "\(Int(logLerp(Double(r.lowerBound), Double(r.upperBound), $0)))" }
        case .shutter:
            guard let r = c.shutterRange else { return [] }
            return stops.map { shutterText(logLerp(r.lowerBound, r.upperBound, $0)) }
        case .wb:
            return stops.map { "\(Int(2500 + 5500 * $0))" }
        case .focus:
            return ["Perto", "", "", "", "Longe"]
        }
    }

    private func apply(_ t: Double) {
        let c = engine.caps
        switch tab {
        case .ev:
            let lo = Double(evRange.lowerBound), hi = Double(evRange.upperBound)
            let v = (lo + (hi - lo) * t) * 10
            engine.setEV(Float(v.rounded() / 10))
        case .iso:
            guard let r = c.isoRange else { return }
            engine.setISO(Float(logLerp(Double(r.lowerBound), Double(r.upperBound), t)))
        case .shutter:
            guard let r = c.shutterRange else { return }
            engine.setShutter(logLerp(r.lowerBound, r.upperBound, t))
        case .wb:
            engine.setKelvin(Float((2500 + 5500 * t) / 50).rounded() * 50)
        case .focus:
            engine.setLens(Float(t))
        }
    }

    private func setAuto() {
        switch tab {
        case .ev, .iso, .shutter: engine.setExposureAuto()
        case .wb: engine.setWBAuto()
        case .focus: engine.setFocusAuto()
        }
    }

    // MARK: Básico | Pro

    /// Básico: a câmera troca de lente sozinha (EV e WB).
    /// Pro: uma lente por vez, com ISO, obturador e foco manuais.
    /// Sempre no mesmo lugar e com a mesma altura: só a cor da opção ativa desliza.
    private var levelSwitch: some View {
        let pro = store.value.manualLens
        let enabled = engine.position == .back && !engine.isSwitching && !engine.isRecording
        return HStack(spacing: 0) {
            levelOption("Básico", selected: !pro) { setPro(false) }
            levelOption("Pro", selected: pro) { setPro(true) }
        }
        .padding(3)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .opacity(enabled ? 1 : 0.45)
        .allowsHitTesting(enabled)
        .animation(.spring(duration: 0.3), value: pro)
        .animation(.easeInOut(duration: 0.2), value: enabled)
    }

    @Namespace private var levelNamespace

    private func levelOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(Color.dcAmber)
                            .matchedGeometryEffect(id: "level", in: levelNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func setPro(_ on: Bool) {
        guard store.value.manualLens != on else { return }
        store.value.manualLens = on
        engine.flash(on ? "Pro: ISO, obturador e foco liberados" : "Básico: lentes automáticas")
    }

    // MARK: Contas

    private func norm(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard hi > lo else { return 0.5 }
        return min(max((v - lo) / (hi - lo), 0), 1)
    }

    private func logNorm(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard hi > lo, lo > 0, v > 0 else { return 0.5 }
        return min(max(Darwin.log(v / lo) / Darwin.log(hi / lo), 0), 1)
    }

    private func logLerp(_ lo: Double, _ hi: Double, _ t: Double) -> Double {
        guard lo > 0, hi > lo else { return lo }
        return lo * pow(hi / lo, t)
    }
}

func shutterText(_ seconds: Double) -> String {
    guard seconds > 0 else { return "-" }
    if seconds >= 0.5 { return String(format: "%.1f", seconds) }
    return "1/\(Int((1 / seconds).rounded()))"
}

struct ToggleTile: View {
    let title: String
    let on: Bool
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text(detail)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(on ? Color.dcAmber : Color.white.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white.opacity(on ? 0.1 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(on ? Color.dcAmber.opacity(0.8) : Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// Régua horizontal: arraste o dedo para escolher o valor.
struct RulerSlider: View {
    let position: Double
    let labels: [String]
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            VStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    HStack(alignment: .center, spacing: 0) {
                        ForEach(0...16, id: \.self) { i in
                            Rectangle()
                                .fill(Color.white.opacity(i % 4 == 0 ? 0.7 : 0.3))
                                .frame(width: i % 4 == 0 ? 2 : 1, height: i % 4 == 0 ? 20 : 12)
                            if i < 16 { Spacer(minLength: 0) }
                        }
                    }
                    Capsule()
                        .fill(Color.dcAmber)
                        .frame(width: 3, height: 30)
                        .offset(x: CGFloat(position) * (w - 3))
                }
                .frame(height: 30)

                HStack {
                    ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                        Text(label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .lineLimit(1)
                        if index < labels.count - 1 { Spacer(minLength: 0) }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard w > 0 else { return }
                        onChange(min(max(Double(value.location.x / w), 0), 1))
                    }
            )
        }
    }
}
