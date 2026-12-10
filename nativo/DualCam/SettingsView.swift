import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var engine: CameraEngine
    @Environment(\.dismiss) private var dismiss
    @State private var showLogs = false

    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Resolução de saída", selection: $store.value.resolution) {
                        ForEach(OutputResolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    Picker("Quadros por segundo", selection: $store.value.fps) {
                        Text("24").tag(24)
                        Text("30").tag(30)
                        Text("60").tag(60)
                    }

                    Picker("Codec", selection: $store.value.codec) {
                        ForEach(CodecChoice.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Picker("Estabilização", selection: $store.value.stabilization) {
                        ForEach(StabilizationChoice.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Picker("Sensor", selection: $store.value.sensor) {
                        ForEach(SensorMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("Gravação")
                } footer: {
                    Text(qualityNote)
                }

                Section("Enquadramento") {
                    Picker("Início do 16:9", selection: $store.value.bandStart) {
                        ForEach(BandStart.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Grade de terços", isOn: $store.value.grid)
                    Toggle("Nível", isOn: $store.value.level)
                }

                Section("Áudio") {
                    Toggle("Microfone", isOn: $store.value.microphone)
                }

                Section {
                    Toggle("Salvar na galeria", isOn: $store.value.saveToPhotos)
                    Toggle("Manter cópia no app", isOn: $store.value.keepInApp)
                } header: {
                    Text("Salvar")
                } footer: {
                    Text("A cópia no app aparece na Galeria do DualCam e no app Arquivos › DualCam.")
                }

                Section("Diagnóstico") {
                    Button("Logs de diagnóstico") { showLogs = true }
                }

                Section {
                    EmptyView()
                } footer: {
                    Text("DualCam 0.2 · grava 9:16 e 16:9 na mesma tomada")
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { dismiss() }.fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showLogs) { LogView() }
        }
        .tint(Color.dcAmber)
    }

    private var qualityNote: String {
        let v = layout.verticalRect()
        let h = layout.horizontalRect(pan: 0.5)
        // Na cena (em pé): largura x altura
        let vw = Int(v.height), vh = Int(v.width)
        let hw = Int(h.height), hh = Int(h.width)
        let r = store.value.resolution
        var text = "Pixels reais do sensor: 9:16 usa \(vw)×\(vh), 16:9 usa \(hw)×\(hh)."
        if vw < r.shortSide || hh < r.shortSide {
            text += " Em \(r.rawValue), parte da imagem é ampliada (fica menos nítida)."
            if store.value.sensor == .uhd16x9 && r == .p4k {
                text += " Use o sensor 4:3 para um 16:9 mais nítido."
            }
        }
        if store.value.fps == 60 && r == .p4k {
            text += " 4K a 60 qps em dois arquivos é pesado: pode perder quadros e esquentar."
        }
        return text
    }
}
