import AVKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Cor de um vídeo do álbum: escolhe a LUT, ajusta a intensidade e salva uma cópia.
struct ColorView: View {
    let asset: PHAsset
    /// O outro formato do mesmo take.
    let sibling: PHAsset?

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
            .navigationTitle("Cor")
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

            if let sibling {
                ChoiceBar(options: [false, true], selection: $both) {
                    $0 ? "\(Self.format(asset)) e \(Self.format(sibling))" : "Só \(Self.format(asset))"
                }
                .padding(.horizontal, 16)
            }
            Button {
                guard let lut = selected else { return }
                if locked(lut) { openPaywall() } else { save(lut) }
            } label: {
                Label("Salvar cópia", systemImage: selected.map(locked) == true ? "lock.fill" : "square.and.arrow.down.on.square")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.dcAmber))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .disabled(selected == nil || intensity == 0 || player == nil)
            .opacity(selected == nil || intensity == 0 ? 0.4 : 1)
        }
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
        guard let item = await PhotoLibrary.playerItem(for: asset) else {
            message = "Não consegui abrir este vídeo."
            return
        }
        let source = item.asset, filter = preview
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

    private func save(_ lut: Lut) {
        guard saving == nil else { return }
        player?.pause()
        progress = 0
        leftApp = false
        let sources = both ? [asset, sibling].compactMap { $0 } : [asset]
        let amount = intensity
        UIApplication.shared.isIdleTimerDisabled = true
        saving = Task {
            var files: [URL] = []
            do {
                files = try await export(sources, lut: lut, intensity: amount)
                try await PhotoLibrary.saveClips([files])
                saved = files
                message = files.count == 1 ? "Cópia salva no álbum FlowTake." : "2 cópias salvas no álbum FlowTake."
            } catch {
                files.forEach { try? FileManager.default.removeItem(at: $0) }
                if leftApp {
                    message = "A cópia parou porque o app foi para segundo plano. Nada foi salvo."
                } else if !(error is CancellationError) {
                    log("ERRO na cópia com cor: \(error.localizedDescription)")
                    message = "Não consegui salvar a cópia: \(error.localizedDescription)."
                }
            }
            UIApplication.shared.isIdleTimerDisabled = false
            saving = nil
        }
    }

    private func export(_ sources: [PHAsset], lut: Lut, intensity: Double) async throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Self.stamp()
        let total = max(sources.reduce(0) { $0 + $1.duration }, 0.01)
        var done = 0.0, files: [URL] = []
        do {
            for source in sources {
                guard let item = await PhotoLibrary.playerItem(for: source) else {
                    throw LutExporter.Failure.stopped("o vídeo não abriu")
                }
                try await checkSpace(for: item.asset, in: folder)
                let original = PHAssetResource.assetResources(for: source).first?.originalFilename ?? "FlowTake.mp4"
                let name = Self.copyName(of: original, stamp: stamp)
                let url = folder.appendingPathComponent(name)
                let start = done, share = source.duration / total, begin = Date()
                try await LutExporter.export(item.asset, to: url, lut: LutFilter(lut.cube, intensity: intensity)) { p in
                    Task { @MainActor in progress = max(progress, start + p * share) }
                }
                files.append(url)
                done += share
                // A cópia tem a mesma duração: as marcas continuam valendo.
                MarkerStore.save(MarkerStore.markers(forFilename: original), key: MarkerStore.key(forFilename: name))
                log("Cópia com cor: \(name) • \(lut.name) \(Int(intensity * 100))% • \(Int(source.duration)) s de vídeo em \(Int(Date().timeIntervalSince(begin))) s")
            }
        } catch {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        return files
    }

    /// A cópia existe duas vezes por um instante: no app e no Fotos.
    private func checkSpace(for source: AVAsset, in folder: URL) async throws {
        guard let track = try await source.loadTracks(withMediaType: .video).first else { return }
        let rate = Double(try await track.load(.estimatedDataRate))
        let seconds = CMTimeGetSeconds(try await source.load(.duration))
        let needed = Double(LutExporter.bitrate(source: rate)) / 8 * seconds * 2 + 200_000_000
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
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
    static func copyName(of original: String, stamp: String) -> String {
        for format in ["_vertical_9x16", "_horizontal_16x9"] {
            if let r = original.range(of: format) {
                return original.replacingCharacters(in: r, with: "_cor\(stamp)\(format)")
            }
        }
        let name = original as NSString
        let ext = name.pathExtension.isEmpty ? "mp4" : name.pathExtension
        return "\(name.deletingPathExtension)_cor\(stamp).\(ext)"
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HHmmss"
        return f.string(from: Date())
    }

    private static func format(_ a: PHAsset) -> String { a.pixelHeight > a.pixelWidth ? "9:16" : "16:9" }
}
