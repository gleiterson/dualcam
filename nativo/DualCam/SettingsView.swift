import SwiftUI
import AppIntents

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let engine: CameraEngine
    @ObservedObject var purchases: Purchases
    @State private var showPaywall = false
    @State private var redeemCode = false
    @Environment(\.dismiss) private var dismiss
    @State private var showLogs = false
    @State private var showIntro = false
    @State private var lutCount = LutLibrary.count
    @AppStorage("flowtake.show50Hz") private var show50Hz = false

    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ChoiceBar(options: OutputResolution.allCases, selection: $store.value.resolution) { $0.rawValue }
                        .accessibilityLabel("Resolução")

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quadros por segundo")
                        ChoiceBar(options: fpsOptions, selection: $store.value.fps) { "\($0)" }
                            .accessibilityLabel("Quadros por segundo")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Qualidade")
                        ChoiceBar(options: QualityChoice.allCases, selection: $store.value.quality) { $0.label }
                            .accessibilityLabel("Qualidade")
                        Text(storageNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Estabilização", selection: $store.value.stabilization) {
                            ForEach(StabilizationChoice.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Text(store.value.stabilization.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Transição de zoom", selection: $store.value.zoomTransition) {
                            ForEach(ZoomTransition.allCases) { Text($0.label).tag($0) }
                        }
                        Text(store.value.zoomTransition.note + " Só durante a gravação.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Microfone", isOn: $store.value.microphone)
                        .disabled(engine.micDenied)
                    if engine.micDenied {
                        Button("Liberar o microfone nos Ajustes do iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } header: {
                    Text("Gravação")
                } footer: {
                    Text(engine.micDenied ? "\(resolutionSummary) Sem microfone: vídeos sem som." : resolutionSummary)
                }

                Section {
                    Toggle("Grade de terços", isOn: $store.value.grid)
                    Toggle("Nível do horizonte", isOn: $store.value.level)
                    Toggle("Zebra (áreas estouradas)", isOn: $store.value.zebra)
                    Toggle("Histograma", isOn: $store.value.histogram)
                    Toggle("Etiquetas nas molduras", isOn: $store.value.formatLabels)
                    Picker("Guia de rede social", selection: $store.value.socialGuide) {
                        ForEach(SocialGuide.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("Visor")
                } footer: {
                    Text("Guia: sombreia onde TikTok, Reels ou Shorts põem botões e legenda.")
                }

                Section {
                    Toggle("Faixa segue a pessoa (beta)", isOn: $store.value.autoFrame)
                } header: {
                    Text("Enquadramento automático")
                } footer: {
                    Text("A faixa azul segue a pessoa. Se você arrastar, volta a seguir em 2 s.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Margem dos cortes")
                        ChoiceBar(options: [3, 5, 10], selection: $store.value.clipSeconds) { "\($0) s" }
                            .accessibilityLabel("Margem dos cortes")
                    }
                } header: {
                    Text("Marcas e cortes")
                } footer: {
                    Text("Gravando, o volume + marca o momento. Margem: tempo extra no corte.")
                }

                Section {
                    NavigationLink {
                        LutsView(purchases: purchases)
                            .onDisappear { lutCount = LutLibrary.count }
                    } label: {
                        LabeledContent("Minhas LUTs", value: "\(lutCount)")
                    }
                } header: {
                    Text("Cor")
                } footer: {
                    Text("Ver, importar e apagar as suas LUTs.")
                }

                Section {
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                        .frame(maxWidth: .infinity)
                } header: {
                    Text("Gravar sem abrir o app")
                } footer: {
                    Text("Ponha \"Gravar com o FlowTake\" no Botão de Ação ou peça à Siri.")
                }

                Section {
                    Toggle("Mostrar revisão ao terminar", isOn: $store.value.showReview)
                } header: {
                    Text("Depois de gravar")
                } footer: {
                    Text("Tudo vai para o álbum FlowTake, no Fotos.")
                }

                Section {
                    Picker("Formato de vídeo", selection: $store.value.codec) {
                        ForEach(CodecChoice.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Tipo de arquivo", selection: $store.value.fileFormat) {
                        ForEach(FileFormat.allCases) { Text($0.rawValue).tag($0) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Área da câmera", selection: $store.value.sensor) {
                            ForEach(SensorMode.allCases) { Text($0.label).tag($0) }
                        }
                        Text(store.value.sensor.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Mostrar 25 e 50 qps", isOn: $show50Hz)
                    Picker("Controles da câmera", selection: $store.value.manualLens) {
                        Text("Automático").tag(false)
                        Text("Manual").tag(true)
                    }
                    Toggle("Espelhar vídeo da câmera frontal", isOn: $store.value.mirrorFront)
                } header: {
                    Text("Avançado")
                } footer: {
                    Text("Mais compatível: se o vídeo não abrir no PC ou Android. MOV: para Final Cut e DaVinci.")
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
                    Button("Registros de diagnóstico") { showLogs = true }
                } header: {
                    Text("Ajuda")
                } footer: {
                    Text("Reportar abre um e-mail com os registros do app; você revisa antes de enviar.")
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return Purchases.isSideload ? version + " (teste)" : version
    }

    private var storageNote: String {
        let s = store.value
        let mb = s.megabytesPerMinute(frame: layout.storedFrameSize(s.resolution), band: layout.storedBandSize(s.resolution))
        var text = "\(s.quality.note) ~\(mb) MB/min"
        if let minutes = engine.remainingMinutes(settings: s) {
            text += minutes > 600 ? " · +10 h livres" : " · ~\(minutes) min livres"
        }
        return text
    }

    /// 24/30/60 sempre; 25/50 só se ligados em Avançado (ou se já estiverem em uso).
    private var fpsOptions: [Int] {
        show50Hz || [25, 50].contains(store.value.fps) ? [24, 25, 30, 50, 60] : [24, 30, 60]
    }

    /// Frase curta e sempre visível: o que "4K" quer dizer em cada formato.
    private var resolutionSummary: String {
        let r = store.value.resolution
        func name(_ short: CGFloat) -> String { short >= 2160 ? "4K" : short >= 1440 ? "1440p" : "1080p" }
        let frame = layout.storedFrameSize(r), band = layout.storedBandSize(r)
        let v = name(min(frame.width, frame.height)), h = name(min(band.width, band.height))
        var text = v == h ? "9:16 e 16:9 em \(v)." : "Em pé: 9:16 em \(v), 16:9 em \(h)."
        if r == .p4k && store.value.fps >= 50 { text += " 4K a \(store.value.fps) qps pode esquentar." }
        return text
    }
}
