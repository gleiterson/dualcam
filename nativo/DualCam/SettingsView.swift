import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let engine: CameraEngine
    @ObservedObject var purchases: Purchases
    @State private var showPaywall = false
    @State private var redeemCode = false
    @Environment(\.dismiss) private var dismiss
    @State private var showLogs = false
    @State private var showIntro = false

    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ChoiceBar(options: OutputResolution.allCases, selection: $store.value.resolution) { $0.rawValue }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quadros por segundo")
                        ChoiceBar(options: [24, 25, 30, 50, 60], selection: $store.value.fps) { "\($0)" }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Qualidade")
                        ChoiceBar(options: QualityChoice.allCases, selection: $store.value.quality) { $0.label }
                        Text(storageNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Codec", selection: $store.value.codec) {
                        ForEach(CodecChoice.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Picker("Formato do arquivo", selection: $store.value.fileFormat) {
                        ForEach(FileFormat.allCases) { Text($0.rawValue).tag($0) }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Estabilização", selection: $store.value.stabilization) {
                            ForEach(StabilizationChoice.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Text(store.value.stabilization.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
                    Toggle("Etiquetas nas molduras", isOn: $store.value.formatLabels)
                    Picker("Guia de rede social", selection: $store.value.socialGuide) {
                        ForEach(SocialGuide.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("Ajudas no visor")
                } footer: {
                    Text("O guia das redes sociais sombreia, no 9:16, onde o TikTok, o Instagram (Reels) ou o YouTube (Shorts) colocam os botões e a legenda, para nada importante ficar escondido. As áreas são aproximadas e não aparecem no vídeo.")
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

                Section {
                    Toggle("Faixa segue a pessoa (beta)", isOn: $store.value.autoFrame)
                } header: {
                    Text("Enquadramento automático")
                } footer: {
                    Text("A faixa azul acompanha sozinha a pessoa no quadro, com movimento suave. Se você arrastar a faixa, ela espera 2 s e volta a seguir. Com a faixa travada, fica parada. Tudo é feito no iPhone.")
                }

                Section {
                    ChoiceBar(options: [3, 5], selection: $store.value.clipSeconds) { "\($0) s" }
                } header: {
                    Text("Margem dos cortes")
                } footer: {
                    Text("No álbum do app, a tesoura embaixo do vídeo salva clipes a partir das marcas. Com a margem ligada, o corte ganha esse tempo a mais para não pegar uma fala pela metade. O original não muda: os cortes viram vídeos novos no álbum.")
                }

                Section {
                    Toggle("Microfone", isOn: $store.value.microphone)
                        .disabled(engine.micDenied)
                    if engine.micDenied {
                        Button("Liberar o microfone nos Ajustes do iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } header: {
                    Text("Áudio")
                } footer: {
                    if engine.micDenied {
                        Text("O FlowTake está sem permissão de microfone: os vídeos saem sem som.")
                    }
                }

                Section {
                    Toggle("Mostrar revisão ao terminar", isOn: $store.value.showReview)
                } header: {
                    Text("Depois de gravar")
                } footer: {
                    Text("Tudo é salvo no álbum FlowTake do app Fotos. Toque no botão da galeria (embaixo, à esquerda) para ver as gravações.")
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

                Section {
                    Button { showIntro = true } label: {
                        Label("Como funciona", systemImage: "questionmark.circle")
                    }
                    Link(destination: AppLinks.reportURL()) {
                        Label("Reportar problema", systemImage: "ladybug")
                    }
                    Link(destination: AppLinks.reviewURL) {
                        Label("Avaliar o FlowTake", systemImage: "star")
                    }
                    ShareLink(item: AppLinks.storeURL,
                              message: Text("FlowTake: grave uma vez e saia com o vídeo 9:16 e o 16:9.")) {
                        Label("Compartilhar o FlowTake", systemImage: "square.and.arrow.up")
                    }
                    Button("Logs de diagnóstico") { showLogs = true }
                } header: {
                    Text("Ajuda")
                } footer: {
                    Text("Reportar problema abre um e-mail para o suporte com a versão do app, o modelo do iPhone e os últimos registros do app. Você vê tudo antes de enviar.")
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
            .fullScreenCover(isPresented: $showIntro) { OnboardingView { showIntro = false } }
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

    private var storageNote: String {
        let s = store.value
        let mb = s.megabytesPerMinute(frame: layout.storedFrameSize(s.resolution), band: layout.storedBandSize(s.resolution))
        var text = "\(s.quality.note) ~\(mb) MB/min"
        if s.mode == .dual { text += " (os dois arquivos)" }
        if let minutes = engine.remainingMinutes(settings: s) {
            text += minutes > 600 ? " · mais de 10 h livres" : " · ~\(minutes) min livres"
        }
        return text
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
            text += " O modo 4:3 pode não existir acima de 30 qps: o app usa o melhor disponível."
        }
        if store.value.fps >= 50 && r == .p4k {
            text += " 4K a \(store.value.fps) qps em dois arquivos é pesado: pode perder quadros e esquentar."
        }
        if store.value.fps == 25 || store.value.fps == 50 {
            text += " 25 e 50 qps evitam a cintilação de lâmpadas em redes de 50 Hz; no Brasil a rede é 60 Hz, então prefira 30 ou 60 se a luz piscar."
        }
        return text
    }
}
