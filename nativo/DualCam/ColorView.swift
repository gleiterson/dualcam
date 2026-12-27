import AVFoundation
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Cor de um vídeo ou de uma foto do álbum: escolhe as LUTs (em camadas), ajusta a intensidade de cada uma e salva no lugar ou numa cópia.
struct ColorView: View {
    let asset: PHAsset
    /// O outro formato do mesmo take.
    let sibling: PHAsset?
    /// O item foi alterado no lugar (com o aviso para mostrar).
    var onReplace: (String) -> Void = { _ in }

    @EnvironmentObject private var purchases: Purchases
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var player: AVPlayer?
    @State private var clock = PlayerClock()
    @State private var composition: AVVideoComposition?
    /// Foto: a original reduzida e ela com a cor.
    @State private var photo: CIImage?
    @State private var photoShown: CGImage?
    @State private var preview = LutFilter()
    @State private var poster: UIImage?
    @State private var thumbs: [String: UIImage] = [:]
    @State private var imported: [Lut] = []
    /// As LUTs escolhidas, na ordem em que são aplicadas.
    @State private var layers: [ColorEdit.Layer] = []
    /// A camada que as miniaturas e a intensidade mudam. Igual a `layers.count` = camada nova, ainda vazia.
    @State private var active = 0
    private static let maxLayers = 5
    /// A fileira mostra as LUTs do app ou as importadas.
    private enum Shelf: Hashable { case app, mine }
    @State private var shelf = Shelf.app
    /// A LUT para onde a fileira rola (a que acabou de ser importada).
    @State private var scrollTarget: String?
    @State private var comparing = false
    /// Controles recolhidos: o vídeo ocupa quase a tela toda.
    @State private var minimized = false
    /// Começa sempre só no vídeo aberto: os dois formatos é escolha de cada vez.
    @State private var both = false
    /// A última cor salva (as camadas, em JSON).
    @AppStorage("flowtake.lastColor") private var lastColor = Data()
    /// O que estava escolhido ao abrir (ou na última cópia salva).
    @State private var start: [ColorEdit.Layer] = []
    @State private var askDiscard = false

    @State private var showImporter = false
    @State private var showPaywall = false
    @State private var deleting: Lut?
    @State private var askHow = false
    /// Mantém o arquivo do Fotos aberto enquanto a tela existe.
    @State private var input: PHContentEditingInput?
    /// A cor que este vídeo já tem.
    @State private var current: ColorEdit?

    @State private var saving: Task<Void, Never>?
    @State private var progress = 0.0
    /// O arquivo está pronto e o Fotos está guardando.
    @State private var storing = false
    @State private var leftApp = false
    @State private var message: String?
    @State private var saved: [URL] = []        // guardados até o aviso fechar (para "Enviar")
    @State private var shareItems: [URL] = []

    private var isPhoto: Bool { asset.mediaType == .image }
    private var isReady: Bool { isPhoto ? photo != nil : player != nil }
    private var luts: [Lut] { Lut.builtIn + imported }
    private var selectedID: String? { layers.indices.contains(active) ? layers[active].lut : nil }
    private func locked(_ lut: Lut) -> Bool { !lut.free && !purchases.hasEverything }
    /// Alguma LUT do vitalício, ou mais de uma camada.
    private func locked(_ list: [ColorEdit.Layer]) -> Bool {
        guard !purchases.hasEverything else { return false }
        return list.count > 1 || list.contains { layer in luts.first { $0.id == layer.lut }.map(locked) ?? false }
    }
    private func cubes(_ list: [ColorEdit.Layer]) -> [(cube: LutCube, intensity: Double)] {
        list.compactMap { layer in luts.first { $0.id == layer.lut }.map { (cube: $0.cube, intensity: layer.intensity) } }
    }
    private static func describe(_ list: [ColorEdit.Layer]) -> String {
        list.map { "\($0.name) \(percent($0.intensity))" }.joined(separator: " + ")
    }
    private static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    /// Tudo o que muda a imagem da prévia.
    private struct Look: Equatable {
        var layers: [ColorEdit.Layer]
        var ready: Bool
    }
    private var look: Look {
        Look(layers: comparing ? [] : layers, ready: composition != nil || photo != nil)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                ZStack {
                    Color.black
                    if let photoShown {
                        Image(decorative: photoShown, scale: 1).resizable().scaledToFit()
                            .accessibilityElement()
                            .accessibilityLabel("Prévia da foto")
                    } else if let player {
                        PlayerScreen(player: player, clock: clock)
                    } else if message == nil {
                        ProgressView()
                    }
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    // Sem linha do tempo, a setinha fica por cima da foto, que ganha espaço.
                    if isPhoto { sizeButtons.padding(.trailing, 16).padding(.bottom, 4) }
                }
                if !isPhoto {
                    HStack(spacing: 10) {
                        PlayerBar(clock: clock).disabled(player == nil)
                        sizeButtons
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 16)
                }
                if !minimized { controls }
            }
            .padding(.bottom, minimized ? 4 : 12)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Cor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar(minimized ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fechar") { if hasChanges { askDiscard = true } else { dismiss() } }
                }
            }
            .overlay { if saving != nil { savingOverlay } }
        }
        .tint(Color.dcAmber)
        .preferredColorScheme(.dark)
        .task { await load() }
        .task(id: look) { await updatePreview() }
        .onDisappear { player?.pause() }
        .onChange(of: scenePhase) { _, phase in
            // O iOS não deixa usar a placa de vídeo com o app em segundo plano.
            if phase == .background, let saving {
                leftApp = true
                saving.cancel()
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .fullScreenCover(isPresented: $showPaywall) { PaywallView(purchases: purchases) }
        .sheet(isPresented: Binding(get: { !shareItems.isEmpty }, set: { if !$0 { shareItems = [] } }),
               onDismiss: discardSaved) {
            ShareSheet(items: shareItems) { shareItems = [] }
        }
        .alert("Apagar esta LUT?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { lut in
            Button("Apagar \(lut.name)", role: .destructive) {
                LutLibrary.remove(lut)
                imported.removeAll { $0.id == lut.id }
                layers.removeAll { $0.lut == lut.id }
                active = max(0, min(active, layers.count - 1))
            }
            Button("Cancelar", role: .cancel) {}
        }
        .alert("Descartar a cor?", isPresented: $askDiscard) {
            Button("Descartar", role: .destructive) { dismiss() }
            Button("Continuar editando", role: .cancel) {}
        } message: {
            Text("A escolha ainda não foi salva.")
        }
        .alert("Salvar", isPresented: $askHow) {
            Button(both && sibling != nil ? "Substituir \(isPhoto ? "as duas fotos" : "os dois vídeos")"
                                          : "Substituir \(isPhoto ? "esta foto" : "este vídeo")") { save(.replace) }
            Button("Criar cópia") { save(.copy) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Ao substituir, dá para voltar ao original.")
        }
        .alert("Cor", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            if !saved.isEmpty { Button("Enviar") { shareItems = saved } }
            Button("OK", role: .cancel) { discardSaved() }
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: Controles

    private var controls: some View {
        VStack(spacing: 14) {
            shelfBar
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        tile(nil)
                        ForEach(shelf == .app ? Lut.builtIn : imported) { tile($0).id($0.id) }
                        if shelf == .mine { importTile }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: scrollTarget) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                    scrollTarget = nil
                }
            }
            HStack(spacing: 12) {
                // Com mais de uma camada, diz de qual é a intensidade.
                if layers.count > 1, layers.indices.contains(active) {
                    Text("\(active + 1)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.dcAmber))
                        .accessibilityLabel("Camada \(active + 1), \(layers[active].name)")
                }
                Slider(value: activeIntensity, in: 0...1)
                    .accessibilityLabel("Intensidade")
                    .disabled(selectedID == nil)
                Text(Self.percent(activeIntensity.wrappedValue))
                    .font(.scaled(14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 48, alignment: .trailing)
                    .opacity(selectedID == nil ? 0.4 : 1)
                compareButton
            }
            .padding(.horizontal, 16)
            .disabled(layers.isEmpty)
            .opacity(layers.isEmpty ? 0.4 : 1)

            if let sibling {
                ChoiceBar(options: [false, true], selection: $both) {
                    $0 ? "\(Self.format(asset)) e \(Self.format(sibling))" : "Só \(Self.format(asset))"
                }
                .padding(.horizontal, 16)
            }
            Button {
                if locked(layers) {
                    openPaywall()
                } else if layers.isEmpty {
                    save(.revert)
                } else {
                    askHow = true
                }
            } label: {
                Label(saveTitle, systemImage: locked(layers) ? "lock.fill" : saveIcon)
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.dcAmber))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.4)
        }
    }

    private var compareButton: some View {
        Text("Antes")
            .font(.scaled(14, weight: .semibold))
            .foregroundStyle(comparing ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Capsule().fill(comparing ? Color.dcAmber : Color.white.opacity(0.12)))
            .onLongPressGesture(minimumDuration: 60, maximumDistance: 200) {} onPressingChanged: { comparing = $0 }
            .accessibilityHint("Segure para ver o original")
    }

    private var sizeButtons: some View {
        HStack(spacing: 10) {
            if minimized { compareButton.disabled(layers.isEmpty).opacity(layers.isEmpty ? 0.4 : 1) }
            minimizeButton
        }
    }

    /// Setinha, como no CapCut: recolhe os controles e toca o vídeo; de novo, traz os controles de volta.
    private var minimizeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { minimized.toggle() }
            if minimized, !isPhoto { clock.play() }
        } label: {
            Image(systemName: minimized ? "chevron.up" : "chevron.down")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(minimized ? "Mostrar controles" : (isPhoto ? "Ver a foto grande" : "Ver o vídeo grande"))
    }

    private var activeIntensity: Binding<Double> {
        Binding(get: { layers.indices.contains(active) ? layers[active].intensity : 1 },
                set: { if layers.indices.contains(active) { layers[active].intensity = $0 } })
    }

    /// De onde vêm as LUTs da fileira e o botão que soma mais uma camada.
    private var shelfBar: some View {
        HStack(spacing: 10) {
            ChoiceBar(options: [Shelf.app, .mine], selection: $shelf) { shelfTitle($0) }
            let adding = !layers.isEmpty && active >= layers.count
            Button { active = adding ? layers.count - 1 : layers.count } label: {
                Label("Camada", systemImage: adding ? "xmark" : "plus")
                    .font(.scaled(13, weight: .semibold))
                    .foregroundStyle(adding ? Color.black : Color.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(adding ? Color.dcAmber : Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(layers.isEmpty || (layers.count >= Self.maxLayers && !adding))
            .opacity(layers.isEmpty || (layers.count >= Self.maxLayers && !adding) ? 0.4 : 1)
            .accessibilityLabel(adding ? "Desistir da nova camada" : "Adicionar camada")
            .accessibilityHint(adding ? "" : "A próxima LUT tocada entra por cima das outras")
        }
        .padding(.horizontal, 16)
    }

    /// Mostra em qual aba estão as camadas em uso: "Do app 1·3".
    private func shelfTitle(_ which: Shelf) -> String {
        let mine = Set(imported.map(\.id))
        let used = layers.indices.filter { mine.contains(layers[$0].lut) == (which == .mine) }.map { "\($0 + 1)" }
        return (which == .app ? "Do app" : "Minhas") + (used.isEmpty ? "" : " " + used.joined(separator: "·"))
    }

    private var importTile: some View {
        Button {
            if purchases.hasEverything { showImporter = true } else { openPaywall() }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: purchases.hasEverything ? "plus" : "lock.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.dcAmber)
                    .frame(width: 68, height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.dcAmber, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                Text("Importar")
                    .font(.scaled(11, weight: .bold))
                    .foregroundStyle(Color.dcAmber)
                    .frame(width: 76)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Importar LUTs")
    }

    /// Tocar numa LUT: em uso, ela vira a camada ativa; já ativa, sai; nova, troca a ativa (ou entra na camada nova).
    private func tap(_ lut: Lut) {
        if let i = layers.firstIndex(where: { $0.lut == lut.id }) {
            if i == active { removeActive() } else { active = i }
        } else {
            pick(lut)
        }
    }

    /// Troca a LUT da camada ativa ou preenche a camada nova.
    private func pick(_ lut: Lut) {
        if layers.indices.contains(active) {
            layers[active].lut = lut.id
            layers[active].name = lut.name
        } else {
            layers.append(.init(lut: lut.id, name: lut.name, intensity: 1))
            active = layers.count - 1
        }
    }

    private func removeActive() {
        if layers.indices.contains(active) { layers.remove(at: active) }
        active = max(0, min(active, layers.count - 1))
    }

    private var hasChanges: Bool { layers != start }

    private func remember() { start = layers }

    private var canSave: Bool {
        guard isReady else { return false }
        return layers.isEmpty ? current != nil : layers.contains { $0.intensity > 0 }
    }

    private var saveTitle: String {
        return layers.isEmpty && current != nil ? "Voltar ao original" : "Salvar"
    }

    private var saveIcon: String {
        return layers.isEmpty && current != nil ? "arrow.uturn.backward" : "square.and.arrow.down"
    }

    private func tile(_ lut: Lut?) -> some View {
        let on = lut == nil ? layers.isEmpty : selectedID == lut?.id
        let used = layers.indices.filter { layers[$0].lut == lut?.id }
        let none = "Original"
        return Button {
            if let lut { tap(lut) } else { layers = []; active = 0 }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Color.white.opacity(0.08)
                    if let image = lut.map({ thumbs[$0.id] }) ?? poster {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.dcAmber : .clear, lineWidth: 2.5))
                .overlay(alignment: .topLeading) {
                    // O número da camada (ou das camadas) em que esta LUT está.
                    if !used.isEmpty {
                        Text(used.map { "\($0 + 1)" }.joined(separator: "·"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(Capsule().fill(on ? Color.dcAmber : Color.white))
                            .padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let lut, locked(lut) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Circle().fill(.black.opacity(0.6)))
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if lut?.expectsLog == true {
                        Text("LOG")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .background(Color.dcFocus, in: RoundedRectangle(cornerRadius: 3))
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    // Tocar de novo na LUT ativa tira a cor.
                    if lut != nil, on {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.dcAmber))
                            .padding(4)
                    }
                }
                Text(lut?.name ?? none)
                    .font(.scaled(11, weight: on ? .bold : .medium))
                    .foregroundStyle(on ? Color.dcAmber : Color.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 76)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let lut, lut.imported {
                Button(role: .destructive) { deleting = lut } label: { Label("Apagar LUT", systemImage: "trash") }
            }
        }
        .accessibilityLabel((lut?.name ?? none) + (lut.map(locked) == true ? ", bloqueada no modo grátis" : ""))
        .accessibilityHint(lut != nil && on ? "Toque para tirar" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var savingOverlay: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: progress).frame(width: 200)
                Text(storing ? "Guardando no Fotos…" : "Salvando \(Int(progress * 100))%").foregroundStyle(.white).monospacedDigit()
                Button("Cancelar") { saving?.cancel() }.buttonStyle(.bordered).tint(.white)
            }
        }
    }

    // MARK: Prévia

    private func load() async {
        poster = await PhotoLibrary.thumbnail(for: asset, side: 68)
        imported = await Task.detached(priority: .userInitiated) { LutLibrary.imported() }.value
        await makeThumbs(luts)
        let opened = await PhotoLibrary.editingInput(for: asset, known: Set(luts.map(\.id)))
        let source = opened?.audiovisualAsset, file = opened?.fullSizeImageURL
        guard let opened, isPhoto ? file != nil : source != nil else {
            message = isPhoto ? "Não consegui abrir esta foto." : "Não consegui abrir este vídeo."
            return
        }
        input = opened
        // Já tem cor do FlowTake: abre o original com a mesma escolha, para trocar em vez de empilhar.
        if let edit = ColorEdit(opened.adjustmentData) {
            current = edit
            layers = edit.layers
        } else if !PhotoLibrary.hasColor(asset, name: PhotoLibrary.filename(of: asset)),
                  let last = try? JSONDecoder().decode([ColorEdit.Layer].self, from: lastColor),
                  last.allSatisfy({ layer in luts.contains { $0.id == layer.lut } }), !locked(last) {
            // Vídeo sem cor: já abre com a última usada. Cópia com cor abre limpa, para não somar sem querer.
            layers = last
        }
        active = max(0, layers.count - 1)
        if let selectedID, imported.contains(where: { $0.id == selectedID }) { shelf = .mine }
        remember()
        if let file, isPhoto {
            photo = await Task.detached(priority: .userInitiated) { LutPhoto.open(file, longSide: 1600) }.value
            if photo == nil { message = "Não consegui abrir esta foto." }
            return
        }
        guard let source else { return }
        let item = AVPlayerItem(asset: source), filter = preview
        _ = try? await source.load(.tracks, .duration)
        let made = await Task.detached(priority: .userInitiated) { LutExporter.preview(source, lut: filter) }.value
        item.videoComposition = made
        composition = made
        let p = AVPlayer(playerItem: item)
        clock.attach(p, duration: (try? await source.load(.duration).seconds) ?? 0)
        player = p
        p.play()
    }

    private func updatePreview() async {
        // Arrastando a intensidade, só o último valor importa.
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return }
        let list = comparing ? [] : cubes(layers)
        if isPhoto {
            guard let photo else { return }
            let made = await Task.detached(priority: .userInitiated) {
                LutPhoto.preview(photo, lut: LutFilter(LutCube.stack(list)))
            }.value
            if !Task.isCancelled { photoShown = made }
            return
        }
        let ready = await Task.detached(priority: .userInitiated) { LutFilter(LutCube.stack(list)) }.value
        guard !Task.isCancelled else { return }
        preview.take(ready)
        guard let player, player.rate == 0 else { return }
        // Pausado, o player só redesenha o quadro quando a composição é trocada.
        player.currentItem?.videoComposition = composition?.copy() as? AVVideoComposition
    }

    private func makeThumbs(_ list: [Lut]) async {
        guard let cg = poster?.cgImage else { return }
        thumbs.merge(await LutThumbs.make(list, from: cg)) { $1 }
    }

    // MARK: Importar

    private func importFiles(_ urls: [URL]) {
        Task {
            let result = await LutLibrary.add(urls)
            imported = LutLibrary.sorted(imported + result.added)
            await makeThumbs(result.added)
            if let first = result.added.first {
                shelf = .mine
                pick(first)
                scrollTarget = first.id
            }
            message = result.notes
        }
    }

    // MARK: Salvar

    private func openPaywall() {
        player?.pause()
        showPaywall = true
    }

    private enum Destination { case replace, copy, revert }

    private func save(_ destination: Destination) {
        guard saving == nil else { return }
        player?.pause()
        progress = 0
        storing = false
        leftApp = false
        let sources = both ? [asset, sibling].compactMap { $0 } : [asset]
        let chosen = layers
        UIApplication.shared.isIdleTimerDisabled = true
        saving = Task {
            do {
                switch destination {
                case .revert:
                    try await PhotoLibrary.revert(sources.map(PhotoLibrary.fresh))
                    finishReplacing("Original de volta")
                case .replace:
                    try await replace(sources, layers: chosen)
                    log("Cor aplicada no lugar: \(Self.describe(chosen)) • \(sources.count) \(isPhoto ? "foto(s)" : "vídeo(s)")")
                    keep(chosen)
                    finishReplacing(sources.count > 1 ? "Cor aplicada \(isPhoto ? "nas duas fotos" : "nos dois vídeos")" : "Cor aplicada")
                case .copy:
                    let files = try await copy(sources, layers: chosen)
                    saved = files
                    keep(chosen)
                    remember()
                    message = files.count == 1 ? "Cópia salva no álbum FlowTake." : "2 cópias salvas no álbum FlowTake."
                }
            } catch {
                if leftApp {
                    message = "Parou porque o app foi para segundo plano. Nada foi salvo."
                } else if !(error is CancellationError), (error as? PHPhotosError)?.code != .userCancelled {
                    log("ERRO ao salvar a cor: \(error.localizedDescription)")
                    message = "Não consegui salvar: \(error.localizedDescription)."
                }
            }
            UIApplication.shared.isIdleTimerDisabled = false
            saving = nil
        }
    }

    private func keep(_ list: [ColorEdit.Layer]) {
        lastColor = (try? JSONEncoder().encode(list)) ?? Data()
    }

    private func finishReplacing(_ notice: String) {
        onReplace(notice)
        dismiss()
    }

    /// Gera o arquivo de cada vídeo, sempre a partir do original quando a cor atual é do FlowTake.
    private func render(_ sources: [PHAsset], layers: [ColorEdit.Layer],
                        to place: (PHAsset, PHContentEditingInput) throws -> URL) async throws {
        if isPhoto { return try await renderPhotos(sources, layers: layers, to: place) }
        let known = Set(luts.map(\.id)), looks = cubes(layers)
        let cube = await Task.detached(priority: .userInitiated) { LutCube.stack(looks) }.value
        let total = max(sources.reduce(0) { $0 + $1.duration }, 0.01)
        var done = 0.0
        for source in sources {
            let asked = Date()
            // O vídeo da tela já está aberto; só o outro formato precisa ser pedido ao Fotos.
            var opened = source.localIdentifier == asset.localIdentifier ? self.input : nil
            if opened == nil { opened = await PhotoLibrary.editingInput(for: source, known: known) }
            guard let input = opened,
                  let video = input.audiovisualAsset else { throw LutExporter.Failure.stopped("o vídeo não abriu") }
            try await LutExporter.checkSpace(for: video, output: .same)
            let url = try place(source, input)
            let start = done, share = source.duration / total, begin = Date()
            try await LutExporter.export(video, to: url, lut: LutFilter(cube)) { p in
                Task { @MainActor in progress = max(progress, start + p * share) }
            }
            withExtendedLifetime(input) {}
            done += share
            log("Vídeo com cor: abrir \(String(format: "%.1f", begin.timeIntervalSince(asked))) s • \(url.lastPathComponent) • \(Self.describe(layers)) • \(Int(source.duration)) s de vídeo em \(String(format: "%.1f", Date().timeIntervalSince(begin))) s")
        }
    }

    private func renderPhotos(_ sources: [PHAsset], layers: [ColorEdit.Layer],
                              to place: (PHAsset, PHContentEditingInput) throws -> URL) async throws {
        let known = Set(luts.map(\.id)), looks = cubes(layers)
        let filter = await Task.detached(priority: .userInitiated) { LutFilter(LutCube.stack(looks)) }.value
        for (i, source) in sources.enumerated() {
            try Task.checkCancellation()
            var opened = source.localIdentifier == asset.localIdentifier ? self.input : nil
            if opened == nil { opened = await PhotoLibrary.editingInput(for: source, known: known) }
            guard let input = opened, let file = input.fullSizeImageURL else { throw LutExporter.Failure.stopped("a foto não abriu") }
            let url = try place(source, input), begin = Date()
            try await Task.detached(priority: .userInitiated) { try LutPhoto.export(file, to: url, lut: filter) }.value
            withExtendedLifetime(input) {}
            progress = Double(i + 1) / Double(sources.count)
            log("Foto com cor: \(url.lastPathComponent) • \(Self.describe(layers)) • \(String(format: "%.1f", Date().timeIntervalSince(begin))) s")
        }
        try Task.checkCancellation()
    }

    /// Entrega ao Fotos, medindo o tempo: esta parte é do iPhone e não tem porcentagem.
    private func store(_ work: () async throws -> Void) async throws {
        storing = true
        defer { storing = false }
        let begin = Date()
        try await work()
        log("Fotos guardou em \(String(format: "%.1f", Date().timeIntervalSince(begin))) s")
    }

    private func replace(_ sources: [PHAsset], layers: [ColorEdit.Layer]) async throws {
        let recipe = try ColorEdit(layers: layers).adjustmentData()
        var edits: [(PHAsset, PHContentEditingOutput)] = []
        try await render(sources, layers: layers) { source, input in
            let output = PHContentEditingOutput(contentEditingInput: input)
            output.adjustmentData = recipe
            edits.append((PhotoLibrary.fresh(source), output))
            return try output.renderedContentURL(for: isPhoto ? .jpeg : .quickTimeMovie)
        }
        try await store { try await PhotoLibrary.replace(edits) }
    }

    private func copy(_ sources: [PHAsset], layers: [ColorEdit.Layer]) async throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tag = "cor" + Self.stamp()
        var files: [URL] = [], names: [(original: String, copy: String)] = []
        do {
            try await render(sources, layers: layers) { source, _ in
                let original = PhotoLibrary.filename(of: source) ?? (isPhoto ? "FlowTake.jpg" : "FlowTake.mp4")
                var name = Self.copyName(of: original, tag: tag)
                // A cópia da foto é sempre JPEG, mesmo que a original seja HEIC.
                if isPhoto { name = (name as NSString).deletingPathExtension + ".jpg" }
                files.append(folder.appendingPathComponent(name))
                names.append((original, name))
                return folder.appendingPathComponent(name)
            }
            try await store { try await PhotoLibrary.saveClips([files]) }
        } catch {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        // A cópia tem a mesma duração: as marcas continuam valendo.
        if isPhoto { return files }
        for n in names {
            MarkerStore.save(MarkerStore.markers(forFilename: n.original), key: MarkerStore.key(forFilename: n.copy))
        }
        return files
    }

    private func discardSaved() {
        saved.forEach { try? FileManager.default.removeItem(at: $0) }
        saved = []
    }

    /// "…_191200_vertical_9x16.mp4" → "…_191200_cor143012_vertical_9x16.mp4": os dois formatos da cópia
    /// ficam juntos na galeria e não se misturam com os originais.
    static func copyName(of original: String, tag: String) -> String {
        for format in ["_vertical_9x16", "_horizontal_16x9"] {
            if let r = original.range(of: format) {
                return original.replacingCharacters(in: r, with: "_\(tag)\(format)")
            }
        }
        let name = original as NSString
        let ext = name.pathExtension.isEmpty ? "mp4" : name.pathExtension
        return "\(name.deletingPathExtension)_\(tag).\(ext)"
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HHmmss"
        return f.string(from: Date())
    }

    private static func format(_ a: PHAsset) -> String { a.pixelHeight > a.pixelWidth ? "9:16" : "16:9" }
}
