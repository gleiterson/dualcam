import AVKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Cor de um vídeo do álbum: escolhe a LUT, ajusta a intensidade e salva no lugar ou numa cópia.
/// Também prepara a cópia para o Instagram (com ou sem LUT).
struct ColorView: View {
    enum Purpose: String, Identifiable {
        case color, instagram
        var id: String { rawValue }
    }

    let asset: PHAsset
    /// O outro formato do mesmo take.
    let sibling: PHAsset?
    var purpose: Purpose = .color
    /// O vídeo foi alterado no lugar.
    var onReplace: () -> Void = {}

    @EnvironmentObject private var purchases: Purchases
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var player: AVPlayer?
    @State private var composition: AVVideoComposition?
    @State private var preview = LutFilter()
    @State private var poster: UIImage?
    @State private var thumbs: [String: UIImage] = [:]
    @State private var imported: [Lut] = []
    @State private var selectedID: String?
    @State private var intensity = 1.0
    @State private var comparing = false
    @AppStorage("flowtake.colorBoth") private var both = false

    @State private var showImporter = false
    @State private var showPaywall = false
    @State private var deleting: Lut?
    @State private var askHow = false
    /// Mantém o arquivo do Fotos aberto enquanto a tela existe.
    @State private var input: PHContentEditingInput?
    /// A cor que este vídeo já tem.
    @State private var current: ColorEdit?
    @State private var info = ""

    @State private var saving: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var leftApp = false
    @State private var message: String?
    @State private var saved: [URL] = []        // guardados até o aviso fechar (para "Enviar")
    @State private var shareItems: [URL] = []

    private var luts: [Lut] { Lut.builtIn + imported }
    private var selected: Lut? { luts.first { $0.id == selectedID } }
    private func locked(_ lut: Lut) -> Bool { !lut.free && !purchases.hasEverything }

    /// Tudo o que muda a imagem da prévia.
    private struct Look: Equatable {
        var id: String?
        var intensity: Double
        var ready: Bool
    }
    private var look: Look {
        Look(id: comparing ? nil : selectedID, intensity: intensity, ready: composition != nil)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ZStack {
                    Color.black
                    if let player { VideoPlayer(player: player) } else { ProgressView() }
                }
                .frame(maxHeight: .infinity)
                controls
            }
            .padding(.bottom, 12)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(purpose == .instagram ? "Instagram" : "Cor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if purchases.hasEverything { showImporter = true } else { openPaywall() }
                    } label: { Label("Importar LUT", systemImage: "square.and.arrow.down") }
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
            ShareSheet(items: shareItems)
        }
        .confirmationDialog("Apagar esta LUT?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { lut in
            Button("Apagar \(lut.name)", role: .destructive) {
                LutLibrary.remove(lut)
                imported.removeAll { $0.id == lut.id }
                if selectedID == lut.id { selectedID = nil }
            }
        }
        .confirmationDialog("Salvar", isPresented: $askHow, titleVisibility: .visible) {
            Button(both && sibling != nil ? "Substituir os dois vídeos" : "Substituir este vídeo") { save(.replace) }
            Button("Criar cópia") { save(.copy) }
        } message: {
            Text("Ao substituir, dá para voltar ao original.")
        }
        .alert(purpose == .instagram ? "Instagram" : "Cor", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            if !saved.isEmpty { Button("Enviar") { shareItems = saved } }
            Button("OK", role: .cancel) { discardSaved() }
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: Controles

    private var controls: some View {
        VStack(spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    tile(nil)
                    ForEach(luts) { tile($0) }
                }
                .padding(.horizontal, 16)
            }
            HStack(spacing: 12) {
                Slider(value: $intensity, in: 0...1)
                    .accessibilityLabel("Intensidade")
                Text("\(Int((intensity * 100).rounded()))%")
                    .font(.scaled(14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 48, alignment: .trailing)
                Text("Antes")
                    .font(.scaled(14, weight: .semibold))
                    .foregroundStyle(comparing ? Color.black : Color.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(comparing ? Color.dcAmber : Color.white.opacity(0.12)))
                    .onLongPressGesture(minimumDuration: 60, maximumDistance: 200) {} onPressingChanged: { comparing = $0 }
                    .accessibilityHint("Segure para ver o original")
            }
            .padding(.horizontal, 16)
            .disabled(selected == nil)
            .opacity(selected == nil ? 0.4 : 1)

            if let sibling, purpose == .color {
                ChoiceBar(options: [false, true], selection: $both) {
                    $0 ? "\(Self.format(asset)) e \(Self.format(sibling))" : "Só \(Self.format(asset))"
                }
                .padding(.horizontal, 16)
            }
            if purpose == .instagram, !info.isEmpty {
                Text(info).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button {
                if let lut = selected, locked(lut) {
                    openPaywall()
                } else if purpose == .instagram {
                    save(.instagram)
                } else if selected == nil {
                    save(.revert)
                } else {
                    askHow = true
                }
            } label: {
                Label(saveTitle, systemImage: selected.map(locked) == true ? "lock.fill" : saveIcon)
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

    private var canSave: Bool {
        guard player != nil else { return false }
        if purpose == .instagram { return true }
        return selected == nil ? current != nil : intensity > 0
    }

    private var saveTitle: String {
        if purpose == .instagram { return "Salvar e compartilhar" }
        return selected == nil && current != nil ? "Voltar ao original" : "Salvar"
    }

    private var saveIcon: String {
        if purpose == .instagram { return "square.and.arrow.up" }
        return selected == nil && current != nil ? "arrow.uturn.backward" : "square.and.arrow.down"
    }

    private func tile(_ lut: Lut?) -> some View {
        let on = selectedID == lut?.id
        return Button {
            selectedID = lut?.id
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
                Text(lut?.name ?? "Original")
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
        .accessibilityLabel((lut?.name ?? "Original") + (lut.map(locked) == true ? ", bloqueada no modo grátis" : ""))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var savingOverlay: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: progress).frame(width: 200)
                Text("Salvando \(Int(progress * 100))%").foregroundStyle(.white).monospacedDigit()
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
        guard let opened, let source = opened.audiovisualAsset else {
            message = "Não consegui abrir este vídeo."
            return
        }
        input = opened
        // Já tem cor do FlowTake: abre o original com a mesma escolha, para trocar em vez de empilhar.
        if let edit = ColorEdit(opened.adjustmentData) {
            current = edit
            selectedID = edit.lut
            intensity = edit.intensity
        }
        if purpose == .instagram { info = await Self.instagramInfo(source) }
        let item = AVPlayerItem(asset: source), filter = preview
        _ = try? await source.load(.tracks, .duration)
        let made = await Task.detached(priority: .userInitiated) { () -> AVVideoComposition in
            let context = CIContext(options: [.cacheIntermediates: false])
            let c = AVMutableVideoComposition(asset: source) { request in
                request.finish(with: filter.apply(request.sourceImage), context: context)
            }
            c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            return c
        }.value
        item.videoComposition = made
        composition = made
        let p = AVPlayer(playerItem: item)
        player = p
        p.play()
    }

    private func updatePreview() async {
        // Arrastando a intensidade, só o último valor importa.
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return }
        let cube = comparing ? nil : selected?.cube
        let amount = intensity, filter = preview
        await Task.detached(priority: .userInitiated) { filter.set(cube, intensity: amount) }.value
        guard !Task.isCancelled, let player, player.rate == 0 else { return }
        // Pausado, o player só redesenha o quadro quando a composição é trocada.
        player.currentItem?.videoComposition = composition?.copy() as? AVVideoComposition
    }

    private func makeThumbs(_ list: [Lut]) async {
        guard let cg = poster?.cgImage else { return }
        let made = await Task.detached(priority: .userInitiated) { () -> [String: UIImage] in
            let context = CIContext(), base = CIImage(cgImage: cg)
            var out: [String: UIImage] = [:]
            for lut in list {
                if let image = context.createCGImage(LutFilter(lut.cube).apply(base), from: base.extent) {
                    out[lut.id] = UIImage(cgImage: image)
                }
            }
            return out
        }.value
        thumbs.merge(made) { $1 }
    }

    // MARK: Importar

    private func importFiles(_ urls: [URL]) {
        Task {
            let (added, problems) = await Task.detached(priority: .userInitiated) { () -> ([Lut], [String]) in
                var added: [Lut] = [], problems: [String] = []
                for url in urls {
                    do { added.append(try LutLibrary.add(url)) } catch {
                        log("ERRO ao importar LUT \(url.lastPathComponent): \(error.localizedDescription)")
                        problems.append("\(url.lastPathComponent): \(error.localizedDescription).")
                    }
                }
                return (added, problems)
            }.value
            imported = (imported + added).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            await makeThumbs(added)
            if let first = added.first { selectedID = first.id }
            var notes = problems
            let forLog = added.filter(\.expectsLog)
            if !forLog.isEmpty {
                notes.append("\(forLog.map(\.name).joined(separator: ", ")): feita para vídeo em Log. "
                             + "Nos vídeos do FlowTake a cor sai exagerada; prefira a versão Rec. 709.")
            }
            if !notes.isEmpty { message = notes.joined(separator: "\n") }
        }
    }

    // MARK: Salvar

    private func openPaywall() {
        player?.pause()
        showPaywall = true
    }

    private enum Destination { case replace, copy, instagram, revert }

    private func save(_ destination: Destination) {
        guard saving == nil else { return }
        player?.pause()
        progress = 0
        leftApp = false
        let sources = both && purpose == .color ? [asset, sibling].compactMap { $0 } : [asset]
        let lut = selected, amount = intensity
        UIApplication.shared.isIdleTimerDisabled = true
        saving = Task {
            do {
                switch destination {
                case .revert:
                    try await PhotoLibrary.revert(sources.map(PhotoLibrary.fresh))
                    finishReplacing()
                case .replace:
                    guard let lut else { break }
                    try await replace(sources, lut: lut, intensity: amount)
                    log("Cor aplicada no lugar: \(lut.name) \(Int(amount * 100))% • \(sources.count) vídeo(s)")
                    finishReplacing()
                case .copy:
                    let files = try await copy(sources, lut: lut, intensity: amount, output: .same)
                    saved = files
                    message = files.count == 1 ? "Cópia salva no álbum FlowTake." : "2 cópias salvas no álbum FlowTake."
                case .instagram:
                    let files = try await copy(sources, lut: lut, intensity: amount, output: .instagram)
                    saved = files
                    shareItems = files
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

    private func finishReplacing() {
        onReplace()
        dismiss()
    }

    /// Gera o arquivo de cada vídeo, sempre a partir do original quando a cor atual é do FlowTake.
    private func render(_ sources: [PHAsset], lut: Lut?, intensity: Double, output: LutExporter.Output,
                        to place: (PHAsset, PHContentEditingInput) throws -> URL) async throws {
        let known = Set(luts.map(\.id))
        let total = max(sources.reduce(0) { $0 + $1.duration }, 0.01)
        var done = 0.0
        for source in sources {
            guard let input = await PhotoLibrary.editingInput(for: source, known: known),
                  let video = input.audiovisualAsset else { throw LutExporter.Failure.stopped("o vídeo não abriu") }
            try await checkSpace(for: video)
            let url = try place(source, input)
            let start = done, share = source.duration / total, begin = Date()
            try await LutExporter.export(video, to: url, lut: LutFilter(lut?.cube, intensity: intensity), output: output) { p in
                Task { @MainActor in progress = max(progress, start + p * share) }
            }
            withExtendedLifetime(input) {}
            done += share
            log("Vídeo com cor: \(url.lastPathComponent) • \(lut?.name ?? "sem LUT") \(Int(intensity * 100))% • \(Int(source.duration)) s de vídeo em \(Int(Date().timeIntervalSince(begin))) s")
        }
    }

    private func replace(_ sources: [PHAsset], lut: Lut, intensity: Double) async throws {
        let recipe = try ColorEdit(lut: lut.id, name: lut.name, intensity: intensity).adjustmentData()
        var edits: [(PHAsset, PHContentEditingOutput)] = []
        try await render(sources, lut: lut, intensity: intensity, output: .same) { source, input in
            let output = PHContentEditingOutput(contentEditingInput: input)
            output.adjustmentData = recipe
            edits.append((PhotoLibrary.fresh(source), output))
            return try output.renderedContentURL(for: .quickTimeMovie)
        }
        try await PhotoLibrary.replace(edits)
    }

    private func copy(_ sources: [PHAsset], lut: Lut?, intensity: Double, output: LutExporter.Output) async throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tag = (output == .instagram ? "ig" : "cor") + Self.stamp()
        var files: [URL] = [], names: [(original: String, copy: String)] = []
        do {
            try await render(sources, lut: lut, intensity: intensity, output: output) { source, _ in
                let original = PhotoLibrary.filename(of: source) ?? "FlowTake.mp4"
                let name = Self.copyName(of: original, tag: tag)
                files.append(folder.appendingPathComponent(name))
                names.append((original, name))
                return folder.appendingPathComponent(name)
            }
            try await PhotoLibrary.saveClips([files])
        } catch {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        // A cópia tem a mesma duração: as marcas continuam valendo.
        for n in names {
            MarkerStore.save(MarkerStore.markers(forFilename: n.original), key: MarkerStore.key(forFilename: n.copy))
        }
        return files
    }

    /// "1080×1920 · cerca de 42 MB"
    private static func instagramInfo(_ source: AVAsset) async -> String {
        guard let track = try? await source.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform),
              let (rate, fps) = try? await track.load(.estimatedDataRate, .nominalFrameRate),
              let duration = try? await source.load(.duration) else { return "" }
        let out = CGRect(origin: .zero, size: LutExporter.instagramSize(size)).applying(transform)
        let bits = LutExporter.instagramBitrate(source: Double(rate), fps: Double(fps), seconds: duration.seconds)
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(Double(bits) / 8 * duration.seconds), countStyle: .file)
        return "\(Int(out.width.rounded()))×\(Int(out.height.rounded())) · cerca de \(bytes)"
    }

    /// O arquivo novo existe duas vezes por um instante: no app e no Fotos.
    private func checkSpace(for source: AVAsset) async throws {
        guard let track = try await source.loadTracks(withMediaType: .video).first else { return }
        let rate = Double(try await track.load(.estimatedDataRate))
        let seconds = CMTimeGetSeconds(try await source.load(.duration))
        let needed = Double(LutExporter.bitrate(source: rate)) / 8 * seconds * 2 + 200_000_000
        let free = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? .max
        if Double(free) < needed {
            let text = ByteCountFormatter.string(fromByteCount: Int64(needed), countStyle: .file)
            throw LutExporter.Failure.stopped("falta espaço no iPhone (precisa de \(text) livres)")
        }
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
