import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var engine: CameraEngine
    @ObservedObject var purchases: Purchases
    @State private var showPaywall = false
    @State private var redeemCode = false
    @Environment(\.dismiss) private var dismiss
    @State private var showLogs = false

    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Resolução", selection: $store.value.resolution) {
                        ForEach(OutputResolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quadros por segundo")
                        Picker("Quadros por segundo", selection: $store.value.fps) {
                            Text("24").tag(24)
                            Text("30").tag(30)
                            Text("60").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    Picker("Codec", selection: $store.value.codec) {
                        ForEach(CodecChoice.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Picker("Estabilização", selection: $store.value.stabilization) {
                        ForEach(StabilizationChoice.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Picker("Nitidez do recorte", selection: $store.value.sensor) {
                        ForEach(SensorMode.allCases) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Gravação")
                } footer: {
                    Text(qualityNote)
                }

                Section {
                    Toggle("Grade de terços", isOn: $store.value.grid)
                    Toggle("Nível", isOn: $store.value.level)
                    Toggle("Zebra (áreas estouradas)", isOn: $store.value.zebra)
                    Toggle("Histograma", isOn: $store.value.histogram)
                } header: {
                    Text("Ajudas no visor")
                }

                Section {
                    Picker("Painel PRO", selection: $store.value.manualLens) {
                        Text("Básico").tag(false)
                        Text("Pro").tag(true)
                    }
                    Toggle("Espelhar vídeo da câmera frontal", isOn: $store.value.mirrorFront)
                } header: {
                    Text("Câmera")
                } footer: {
                    Text("Básico: as lentes trocam sozinhas, com EV e WB. Pro: libera ISO, obturador e foco; a troca entre .5× e 1× fica um pouco mais lenta. A câmera frontal sempre aparece espelhada na tela; a opção de espelhar decide como o vídeo é salvo.")
                }

                Section("Áudio") {
                    Toggle("Microfone", isOn: $store.value.microphone)
                }

                Section {
                    Toggle("Mostrar revisão ao terminar", isOn: $store.value.showReview)
                } header: {
                    Text("Depois de gravar")
                } footer: {
                    Text("Tudo é salvo no álbum FlowTake do app Fotos. Toque na miniatura (canto de baixo) para ver as gravações.")
                }

                Section {
                    LabeledContent("Acesso", value: purchases.statusText)
                    if !Purchases.isSideload {
                        if purchases.access != .full {
                            Button("Liberar tudo") { showPaywall = true }
                        }
                        Button("Resgatar código de convidado") { redeemCode = true }
                        Button("Restaurar compra") { Task { await purchases.restore() } }
                    }
                } header: {
                    Text("FlowTake")
                } footer: {
                    HStack(spacing: 14) {
                        Link("Privacidade", destination: Purchases.privacyURL)
                        Link("Suporte", destination: Purchases.supportURL)
                    }
                    .font(.footnote.weight(.semibold))
                }

                Section("Diagnóstico") {
                    Button("Logs de diagnóstico") { showLogs = true }
                }

                Section {
                    EmptyView()
                } footer: {
                    Text("FlowTake \(appVersion) · um take, dois formatos")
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
            .fullScreenCover(isPresented: $showPaywall) { PaywallView(purchases: purchases) }
            .offerCodeRedemption(isPresented: $redeemCode) { _ in Task { await purchases.refresh() } }
            .alert("FlowTake", isPresented: Binding(get: { purchases.message != nil && !showPaywall },
                                                    set: { if !$0 { purchases.message = nil } })) {
                Button("OK") {}
            } message: { Text(purchases.message ?? "") }
        }
        .tint(Color.dcAmber)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var qualityNote: String {
        let r = store.value.resolution
        let frame = layout.storedFrameSize(r)
        let band = layout.storedBandSize(r)
        let fw = Int(frame.width), fh = Int(frame.height)
        let bw = Int(band.width), bh = Int(band.height)
        var text = "Em pé: 9:16 sai em \(fw)×\(fh) e 16:9 em \(bw)×\(bh). "
        text += "Deitado: 16:9 sai em \(fh)×\(fw) (sensor inteiro) e 9:16 em \(bh)×\(bw)."
        if store.value.sensor == .uhd16x9 && r == .p4k {
            text += " \"Mais nítido (4:3)\" dá mais detalhe ao recorte."
        }
        if store.value.sensor == .full4x3 && store.value.fps > 30 {
            text += " O modo 4:3 pode não existir a 60 qps: o app usa o melhor disponível."
        }
        if store.value.fps == 60 && r == .p4k {
            text += " 4K a 60 qps em dois arquivos é pesado: pode perder quadros e esquentar."
        }
        return text
    }
}
