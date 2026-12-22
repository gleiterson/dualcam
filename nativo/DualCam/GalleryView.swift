import SwiftUI
import AVKit
import Photos

/// Abre o app Fotos.
@MainActor
func openPhotosApp() {
    if let url = URL(string: "photos-redirect://") {
        UIApplication.shared.open(url)
    }
}

/// Abre o app Arquivos direto na pasta de gravações do FlowTake (usada quando não há acesso ao Fotos).
func openRecordingsFolder() {
    let path = RecordingFiles.folder.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
    if let url = URL(string: "shareddocuments://" + path) {
        UIApplication.shared.open(url)
    }
}

// MARK: - Miniatura carregada em segundo plano

struct ThumbnailView: View {
    let url: URL
    var maxSide: CGFloat = 220
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.06)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
            }
        }
        .clipped()
        .task(id: url) {
            let u = url, side = maxSide
            image = await Task.detached(priority: .utility) {
                Thumbnails.make(for: u, maxSide: side)
            }.value
        }
    }
}

// MARK: - Ver um arquivo

struct MediaViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if ["mp4", "mov"].contains(url.pathExtension.lowercased()) {
                    let marks = MarkerStore.markers(forFilename: url.lastPathComponent)
                    VStack(spacing: 8) {
                        VideoPlayer(player: player)
                        MarkerChips(markers: marks, tint: MarkerStore.color(forFilename: url.lastPathComponent)) { t in
                            player?.seek(to: MarkerChips.seekTime(for: t))
                            player?.play()
                        }
                    }
                    .onAppear {
                        let p = AVPlayer(url: url)
                        player = p
                        if let first = marks.first { p.seek(to: MarkerChips.seekTime(for: first)) }
                        p.play()
                    }
                    .onDisappear { player?.pause() }
                } else if let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
    }
}

// MARK: - Galeria do app (álbum FlowTake do Fotos)

/// Miniatura de um item do Fotos.
struct AssetThumbnail: View {
    let asset: PHAsset
    var side: CGFloat = 140
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.06)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ProgressView()
            }
        }
        .clipped()
        .task(id: "\(asset.localIdentifier) \(asset.modificationDate?.timeIntervalSince1970 ?? 0)") {
            image = await PhotoLibrary.thumbnail(for: asset, side: side)
        }
    }
}

/// Abre um vídeo ou foto do álbum.
struct AssetViewer: View {
    let asset: PHAsset
    /// Abrir outro item do álbum (o outro formato do mesmo take).
    var onOpen: ((PHAsset) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var image: UIImage?
    @State private var marks: [Double] = []
    @State private var sibling: PHAsset?
    @State private var pendingJob: ClipMaker.Job?
    @AppStorage("flowtake.cutBoth") private var cutBoth = false
    @State private var working = false
    @State private var resultText: String?
    @State private var showCuts = false
    @AppStorage("flowtake.cutMargin") private var cutMargin = true
    @AppStorage("flowtake.cutAfter") private var cutAfter = false
    @State private var tint: Color = .dcAmber   // azul se o vídeo veio da faixa
    @State private var chosenJob: ClipMaker.Job?
    @State private var cutDone = 0
    @State private var cutTotal = 0
    @State private var cutTask: Task<Void, Never>?
    @State private var lastCuts: [URL] = []      // guardados até o resultado fechar (para "Enviar")
    @State private var shareItems: [URL] = []
    @State private var preparingShare = false
    @State private var jumpNotice: String?
    @State private var showColor = false
    @State private var instagramError: String?
    @State private var shareFailed = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if asset.mediaType == .video {
                    if let player {
                        VStack(spacing: 8) {
                            VideoPlayer(player: player)
                                .overlay(alignment: .top) {
                                    if let jumpNotice {
                                        Text(jumpNotice)
                                            .font(.footnote.weight(.semibold))
                                            .padding(.horizontal, 12).padding(.vertical, 6)
                                            .background(.ultraThinMaterial, in: Capsule())
                                            .padding(.top, 10)
                                            .transition(.opacity)
                                            .allowsHitTesting(false)
                                    }
                                }
                            MarkerChips(markers: marks, tint: tint) { t in
                                player.seek(to: MarkerChips.seekTime(for: t))
                                player.play()
                            }
                            actionBar
                        }
                        .overlay {
                            if working {
                                ZStack {
                                    Color.black.opacity(0.5).ignoresSafeArea()
                                    VStack(spacing: 14) {
                                        ProgressView().controlSize(.large).tint(.white)
                                        Text(cutTotal > 1 ? "Cortando \(min(cutDone + 1, cutTotal)) de \(cutTotal)…" : "Cortando…")
                                            .foregroundStyle(.white)
                                            .monospacedDigit()
                                        Button("Cancelar") { cutTask?.cancel() }
                                            .buttonStyle(.bordered)
                                            .tint(.white)
                                    }
                                }
                            }
                        }
                    } else {
                        ProgressView()
                    }
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(viewerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let sibling {
                            Button {
                                onOpen?(sibling)
                                dismiss()
                            } label: { Label("Ver o \(Self.format(sibling))", systemImage: "rectangle.2.swap") }
                        }
                        Button(role: .destructive) {
                            Task { if await PhotoLibrary.delete([asset]) { dismiss() } }
                        } label: {
                            Label("Apagar só este \(Self.format(asset))", systemImage: "trash")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Mais opções")
                    .disabled(working)
                }
                // No vídeo, Enviar fica na barra de baixo.
                if asset.mediaType != .video {
                    ToolbarItem(placement: .topBarTrailing) {
                        if preparingShare {
                            ProgressView()
                        } else {
                            Button { sendAsIs() } label: { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("Enviar")
                        }
                    }
                }
            }
        }
        .task {
            let name = PhotoLibrary.filename(of: asset)
            if let name { tint = MarkerStore.color(forFilename: name) }
            if asset.mediaType == .video {
                if let name {
                    marks = MarkerStore.markers(forFilename: name)
                }
                if let item = await PhotoLibrary.playerItem(for: asset) {
                    let p = AVPlayer(playerItem: item)
                    if let first = marks.first { _ = await p.seek(to: MarkerChips.seekTime(for: first)) }
                    player = p
                    p.play()
                    if let first = marks.first, MarkerChips.seekTime(for: first).seconds > 0.1 {
                        // Avisa que não começou do 0:00 (o vídeo abre um pouco antes da 1ª marca).
                        withAnimation { jumpNotice = "Começando perto da marca 1 · \(MarkerChips.text(first))" }
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { jumpNotice = nil }
                    }
                }
            } else {
                image = await PhotoLibrary.fullImage(for: asset)
            }
            // O outro formato do mesmo take: para "Ver o 16:9" e para cortar os dois.
            if let name { sibling = await Self.findSibling(of: asset, name: name) }
        }
        .interactiveDismissDisabled(working)
        .shareFailedAlert($shareFailed)
        .alert("Instagram", isPresented: Binding(get: { instagramError != nil }, set: { if !$0 { instagramError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(instagramError ?? "")
        }
        .fullScreenCover(isPresented: $showColor) {
            ColorView(asset: asset, sibling: sibling) { notice in
                // O vídeo mudou no lugar: mostra a versão nova.
                Task {
                    player?.replaceCurrentItem(with: await PhotoLibrary.playerItem(for: asset))
                    withAnimation { jumpNotice = notice }
                    try? await Task.sleep(for: .seconds(2.5))
                    withAnimation { if jumpNotice == notice { jumpNotice = nil } }
                }
            }
        }
        .sheet(isPresented: Binding(get: { !shareItems.isEmpty }, set: { if !$0 { shareItems = [] } }),
               onDismiss: discardCuts) {
            ShareSheet(items: shareItems) { shareItems = [] }
        }
        .onDisappear { player?.pause() }
        .sheet(isPresented: $showCuts, onDismiss: {
            // Escolheu um corte: segue depois que a lista fecha.
            if let job = chosenJob {
                chosenJob = nil
                request(job)
            }
        }) {
            cutSheet
        }
        .alert("Cortes", isPresented: Binding(get: { resultText != nil }, set: { if !$0 { resultText = nil } })) {
            if !lastCuts.isEmpty {
                Button("Enviar") { shareItems = lastCuts }
                Button("Ver no álbum") { discardCuts(); dismiss() }
            }
            Button("OK", role: .cancel) { discardCuts() }
        } message: {
            Text(resultText ?? "")
        }
    }

    // MARK: Barra de ações

    /// O que se faz com o vídeo, com nome e a um toque (docs/ERROS_CONHECIDOS.md, comportamentos aprovados).
    private var actionBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                barButton("Cor", icon: "camera.filters") {
                    player?.pause()
                    showColor = true
                }
                if !marks.isEmpty {
                    barButton("Cortar", icon: "scissors") { showCuts = true }
                }
                // O original só é copiado quando a pessoa toca em Enviar (vídeos 4K pesam GBs).
                barButton("Enviar", icon: "square.and.arrow.up", busy: preparingShare) { sendAsIs() }
            }
            Button { sendToInstagram() } label: {
                Label("Instagram", systemImage: "camera")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.dcAmber))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Abre este vídeo no Instagram")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .disabled(working || preparingShare)
    }

    private func barButton(_ title: String, icon: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if busy {
                    ProgressView().frame(height: 22)
                } else {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                }
                Text(title).font(.scaled(12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: Enviar

    private func sendAsIs() {
        preparingShare = true
        Task {
            if let url = await PhotoLibrary.exportFile(for: asset) { shareItems = [url] } else { shareFailed = true }
            preparingShare = false
        }
    }

    /// Prepara e já abre o compartilhar. O arquivo é apagado quando a folha fecha.
    /// Abre o Instagram já com este vídeo, sem o compartilhar do iPhone e sem criar cópia.
    /// O endereço não é documentado pela Meta: se falhar, o botão Enviar continua servindo.
    private func sendToInstagram() {
        player?.pause()
        guard let url = URL(string: "instagram://library?LocalIdentifier=\(asset.localIdentifier)") else { return }
        UIApplication.shared.open(url) { opened in
            log("Instagram: \(opened ? "aberto direto" : "não abriu")")
            if !opened { instagramError = "Não consegui abrir o Instagram. Confira se ele está instalado neste iPhone." }
        }
    }

    // MARK: Cortes nas marcas

    /// Lista de cortes (rola, cabe qualquer quantidade de marcas).
    private var cutSheet: some View {
        let secs = SettingsStore.saved().clipSeconds
        let margin = cutMargin ? Double(secs) : 0
        let duration = asset.duration
        func range(_ job: ClipMaker.Job) -> String {
            guard let r = ClipMaker.ranges(for: job, markers: marks, duration: duration, seconds: margin).first else { return "" }
            return "\(MarkerChips.text(r.lowerBound)) → \(MarkerChips.text(r.upperBound))"
        }
        return NavigationStack {
            List {
                // Escolhe aqui (e fica lembrado) se corta só este vídeo ou os dois formatos.
                if let sibling {
                    Section {
                        ChoiceBar(options: [false, true], selection: $cutBoth) {
                            $0 ? "Os dois formatos" : "Só este (\(Self.format(asset)))"
                        }
                        .accessibilityLabel("Cortar qual vídeo")
                    } footer: {
                        Text(cutBoth ? "Os cortes saem em \(Self.format(asset)) e \(Self.format(sibling))." : "O original não muda.")
                    }
                }
                Section {
                    Toggle(isOn: $cutMargin) {
                        Label("Margem de \(secs) s", systemImage: "arrow.left.and.right.square")
                    }
                } footer: {
                    Text(cutMargin
                         ? (cutAfter ? "Ligada: o clipe começa \(secs) s antes da marca." : "Ligada: o clipe vai \(secs) s além da marca.")
                           + " Nos trechos entre marcas, \(secs) s nas duas pontas."
                         : "Desligada: os cortes saem exatamente nas marcas.")
                }
                Section {
                    // ChoiceBar, nunca Picker segmentado: o do sistema "volta" a escolha (ver docs/ERROS_CONHECIDOS.md).
                    ChoiceBar(options: [false, true], selection: $cutAfter) { $0 ? "Depois da marca" : "Antes da marca" }
                        .accessibilityLabel("Clipe de uma marca pega")
                } header: {
                    Text("Clipe de uma marca pega")
                } footer: {
                    Text(cutAfter ? "Da marca até a próxima, ou até o fim." : "Da marca anterior, ou do início, até a marca.")
                }
                Section("Clipe de uma marca") {
                    ForEach(Array(marks.enumerated()), id: \.offset) { i, t in
                        cutRow("Marca \(i + 1) · \(MarkerChips.text(t))", detail: range(.clip(t, after: cutAfter)), icon: "bookmark.fill") {
                            chosenJob = .clip(t, after: cutAfter)
                        }
                    }
                }
                if marks.count >= 2 {
                    Section("Trecho entre marcas") {
                        ForEach(0..<(marks.count - 1), id: \.self) { i in
                            cutRow("Marca \(i + 1) → \(i + 2)",
                                   detail: range(.between(marks[i], marks[i + 1])),
                                   icon: "arrow.left.and.right") { chosenJob = .between(marks[i], marks[i + 1]) }
                        }
                    }
                }
                // Conta as partes de verdade (marcas muito perto do início ou do fim não viram parte).
                let parts = ClipMaker.ranges(for: .split, markers: marks, duration: duration, seconds: 0).count
                if parts >= 2 {
                    Section {
                        cutRow("Dividir o vídeo nas marcas", detail: "\(parts) partes", icon: "square.split.2x1") {
                            chosenJob = .split
                        }
                    } footer: {
                        Text("Corta exatamente nas marcas, sem margem de \(secs) s.")
                    }
                }
            }
            .navigationTitle("Cortar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { showCuts = false } }
            }
        }
        .tint(tint)
        .presentationDetents([.medium, .large])
    }

    private func cutRow(_ title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            showCuts = false
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(detail).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private func request(_ job: ClipMaker.Job) {
        pendingJob = job
        run(job, both: cutBoth && sibling != nil)
    }

    private func run(_ job: ClipMaker.Job, both: Bool) {
        guard !working else { return }
        working = true
        player?.pause()
        // Margem só quando ligada; dividir nas marcas nunca usa margem.
        let seconds = cutMargin ? Double(SettingsStore.saved().clipSeconds) : 0
        var sources = [asset]
        if both, let sibling { sources.append(sibling) }
        cutDone = 0
        cutTotal = sources.reduce(0) {
            $0 + ClipMaker.ranges(for: job, markers: marks, duration: $1.duration, seconds: seconds).count
        }
        cutTask = Task {
            var perSource: [[URL]] = []
            for src in sources {
                if Task.isCancelled { break }
                guard let url = await PhotoLibrary.exportFile(for: src) else { continue }
                let ranges = ClipMaker.ranges(for: job, markers: marks, duration: src.duration, seconds: seconds)
                perSource.append(await ClipMaker.cut(url, ranges: ranges, job: job) { Task { @MainActor in cutDone += 1 } })
                try? FileManager.default.removeItem(at: url)   // cópia temporária do original
            }
            if Task.isCancelled {
                perSource.flatMap { $0 }.forEach { try? FileManager.default.removeItem(at: $0) }
                working = false
                resultText = "Corte cancelado. Nada foi salvo."
                return
            }
            // Agrupa o mesmo trecho dos dois formatos (a galeria mostra como um take).
            let count = perSource.map(\.count).max() ?? 0
            let groups = (0..<count).map { i in perSource.compactMap { i < $0.count ? $0[i] : nil } }
            let total = groups.reduce(0) { $0 + $1.count }
            var message: String
            if total == 0 {
                message = "Não consegui cortar este vídeo (Ajustes › Reportar problema)."
            } else {
                do {
                    try await PhotoLibrary.saveClips(groups)
                    message = total == 1 ? "1 vídeo novo salvo no álbum FlowTake." : "\(total) vídeos novos salvos no álbum FlowTake."
                } catch {
                    log("ERRO ao salvar cortes: \(error.localizedDescription)")
                    message = "Não consegui salvar os cortes no Fotos."
                }
            }
            // Os arquivos ficam até o resultado fechar, para o botão "Enviar".
            lastCuts = message.contains("salvo") ? groups.flatMap { $0 } : []
            if lastCuts.isEmpty { groups.flatMap { $0 }.forEach { try? FileManager.default.removeItem(at: $0) } }
            working = false
            resultText = message
        }
    }

    /// "9:16 · 0:42" no alto do visor.
    private var viewerTitle: String {
        let f = Self.format(asset)
        guard asset.mediaType == .video else { return "Foto \(f)" }
        let s = Int(asset.duration.rounded())
        return "\(f) · \(s / 60):\(String(format: "%02d", s % 60))"
    }

    /// Apaga as cópias temporárias dos cortes (já estão salvos no álbum).
    private func discardCuts() {
        lastCuts.forEach { try? FileManager.default.removeItem(at: $0) }
        lastCuts = []
    }

    private static func format(_ a: PHAsset) -> String {
        a.pixelHeight > a.pixelWidth ? "9:16" : "16:9"
    }

    /// O outro formato do mesmo take (mesmo nome-base de arquivo).
    private static func findSibling(of asset: PHAsset, name: String) async -> PHAsset? {
        let key = MarkerStore.key(forFilename: name)
        let id = asset.localIdentifier
        let mediaType = asset.mediaType
        return await Task.detached(priority: .userInitiated) {
            PhotoLibrary.fetchAssets().first { other in
                guard other.localIdentifier != id, other.mediaType == mediaType,
                      let n = PhotoLibrary.filename(of: other) else { return false }
                return MarkerStore.key(forFilename: n) == key
            }
        }.value
    }
}

struct IdentifiedAsset: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

struct GalleryView: View {
    @StateObject private var store = TakeStore()
    @Environment(\.dismiss) private var dismiss
    @State private var viewing: IdentifiedAsset?
    @State private var sharing: [URL] = []
    @State private var preparingShare: String?
    @State private var shareFailed = false
    let onChange: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !store.hasAccess {
                    VStack(spacing: 12) {
                        Image(systemName: "lock.shield").font(.scaled(40)).foregroundStyle(.secondary)
                        Text("Para ver as gravações aqui, libere o acesso às fotos.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Button("Abrir Ajustes do iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        Text("Enquanto isso, as gravações ficam em Arquivos › No meu iPhone › FlowTake › Gravações.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                        Button("Abrir em Arquivos") { openRecordingsFolder() }
                    }
                    .padding()
                } else if store.takes.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack").font(.scaled(40)).foregroundStyle(.secondary)
                        Text("Nenhuma gravação no álbum FlowTake ainda.").foregroundStyle(.secondary)
                        Button {
                            dismiss()
                        } label: {
                            Label("Gravar meu primeiro take", systemImage: "record.circle")
                                .font(.headline)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                        .padding(.top, 6)
                    }
                } else {
                    List {
                        ForEach(store.takes) { take in
                            takeRow(take)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Álbum FlowTake")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { openPhotosApp() } label: { Label("Fotos", systemImage: "photo.on.rectangle") }
                }
            }
            .sheet(item: $viewing, onDismiss: {
                Task {
                    await store.reload()
                    onChange()
                }
            }) { item in
                AssetViewer(asset: item.asset) { other in
                    // Abre o outro formato logo depois que este fecha.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { viewing = IdentifiedAsset(asset: other) }
                }
            }
            .sheet(isPresented: Binding(get: { !sharing.isEmpty }, set: { if !$0 { sharing = [] } })) {
                ShareSheet(items: sharing) { sharing = [] }
            }
            .shareFailedAlert($shareFailed)
        }
        .task { await store.reload() }
        .tint(Color.dcAmber)
    }

    private func takeRow(_ take: Take) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(take.date, format: .dateTime.day().month().hour().minute())
                    .font(.subheadline.weight(.semibold))
                ForEach(take.tags, id: \.self) { tag in
                    Text(tag)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.15)))
                }
                if take.markCount > 0 {
                    Label("\(take.markCount) \(take.markCount == 1 ? "marca" : "marcas")", systemImage: "bookmark.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.dcAmber)
                }
                Spacer()
                if let d = take.sorted.first?.duration, d > 0 {
                    Text(timeText(d)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if take.isPhoto {
                    Text("Foto").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(take.sorted, id: \.localIdentifier) { asset in
                    let vertical = asset.pixelHeight > asset.pixelWidth
                    let color = take.names[asset.localIdentifier].map { _ in take.bands.contains(asset.localIdentifier) ? Color.dcCyan : .dcAmber }
                        ?? (vertical ? Color.dcAmber : Color.dcCyan)
                    Button {
                        viewing = IdentifiedAsset(asset: asset)
                    } label: {
                        AssetThumbnail(asset: asset)
                            .frame(width: vertical ? 72 : 128, height: vertical ? 128 : 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel(asset.mediaType == .video
                                ? "Vídeo \(vertical ? "9:16" : "16:9"), \(MarkerChips.spoken(asset.duration))"
                                : "Foto \(vertical ? "9:16" : "16:9")")
                            .overlay(alignment: .bottomLeading) {
                                Text("\(vertical ? "9:16" : "16:9") · \(min(asset.pixelWidth, asset.pixelHeight))p")
                                    .font(.scaled(10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 4)
                                    .background(color, in: RoundedRectangle(cornerRadius: 3))
                                    .padding(4)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                if take.sorted.count > 1 {
                    // Quem posta no Reels/TikTok quer só o 9:16: escolhe o que enviar.
                    Menu {
                        ForEach(take.sorted, id: \.localIdentifier) { asset in
                            Button("Enviar só o \(asset.pixelHeight > asset.pixelWidth ? "9:16" : "16:9")") { share(take, only: [asset]) }
                        }
                        Button("Enviar os dois") { share(take, only: take.sorted) }
                    } label: { sendLabel(take) }
                    .buttonStyle(.bordered)
                    .disabled(preparingShare != nil)
                } else {
                    // Um arquivo só: vai direto, sem menu.
                    Button { share(take, only: take.sorted) } label: { sendLabel(take) }
                        .buttonStyle(.bordered)
                        .disabled(preparingShare != nil)
                }
                Spacer()
                Button(role: .destructive) {
                    Task {
                        if await PhotoLibrary.delete(take.assets) {
                            await store.reload()
                            onChange()
                        }
                    }
                } label: {
                    Label("Apagar", systemImage: "trash").font(.subheadline)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func sendLabel(_ take: Take) -> some View {
        if preparingShare == take.id {
            HStack(spacing: 8) {
                ProgressView()
                Text("Preparando…").font(.subheadline.weight(.semibold))
            }
        } else {
            Label("Enviar", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
        }
    }

    private func share(_ take: Take, only assets: [PHAsset]) {
        guard preparingShare == nil else { return }
        preparingShare = take.id
        Task {
            var urls: [URL] = []
            for asset in assets {
                if let url = await PhotoLibrary.exportFile(for: asset) { urls.append(url) }
            }
            preparingShare = nil
            if urls.count == assets.count { sharing = urls } else { shareFailed = true }
        }
    }
}

/// Folha de compartilhamento do iOS (WhatsApp, AirDrop, Salvar em Arquivos…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    /// Terminou ou foi fechada. Sem isso a tela acha que a folha continua aberta e o próximo toque não faz nada.
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, completed, _, _ in
            // Desistiu dentro de um app: a folha continua aberta para escolher outro.
            if completed || activity == nil { DispatchQueue.main.async(execute: onDone) }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension View {
    /// Falha ao preparar o envio sempre avisa: um toque nunca termina sem resposta.
    func shareFailedAlert(_ shown: Binding<Bool>) -> some View {
        alert("Não consegui preparar o envio", isPresented: shown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Confira se há espaço livre no iPhone e tente de novo.")
        }
    }
}

struct IdentifiedURL: Identifiable {
    let url: URL
    var id: URL { url }
}

// MARK: - Revisão logo depois de gravar

struct ReviewView: View {
    let data: ReviewData
    let onOpenGallery: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var viewing: URL?
    @State private var deleting = false

    private func deleteTake() {
        deleting = true
        Task {
            if data.savedToPhotos {
                let names = Set(data.items.map { $0.url.lastPathComponent })
                let assets = await PhotoLibrary.assets(named: names)
                if !assets.isEmpty, await PhotoLibrary.delete(assets) { dismiss() }
            } else {
                data.items.forEach { try? FileManager.default.removeItem(at: $0.url) }
                dismiss()
            }
            deleting = false
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(data.items.count > 1 ? (data.items[0].isVideo ? "2 vídeos prontos" : "2 fotos prontas")
                                      : (data.items.first?.isVideo == true ? "Vídeo pronto" : "Foto pronta"))
                .font(.title3.weight(.bold))
                .padding(.top, 22)

            HStack(alignment: .bottom, spacing: 12) {
                ForEach(data.items) { item in
                    let vertical = item.format == "9:16"
                    VStack(spacing: 6) {
                        Button {
                            viewing = item.url
                        } label: {
                            ThumbnailView(url: item.url, maxSide: 400)
                                .accessibilityLabel("\(item.isVideo ? "Vídeo" : "Foto") \(item.format)")
                                .frame(width: vertical ? 120 : 190, height: vertical ? 213 : 107)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .center) {
                                    if item.isVideo {
                                        Image(systemName: "play.circle.fill")
                                            .font(.scaled(34))
                                            .foregroundStyle(.white.opacity(0.85))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        FileInfoText(item: item)
                    }
                }
            }

            Label(data.message, systemImage: data.savedToPhotos ? "checkmark.circle.fill" : "info.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(data.savedToPhotos ? Color.dcGreen : Color.secondary)

            HStack(spacing: 10) {
                Menu {
                    if data.items.count > 1 {
                        ForEach(data.items) { item in
                            ShareLink(item: item.url) { Text("Enviar só o \(item.format)") }
                        }
                        ShareLink(items: data.items.map(\.url)) { Text("Enviar os dois") }
                    } else {
                        ShareLink(items: data.items.map(\.url)) { Text("Enviar") }
                    }
                } label: {
                    Label("Enviar", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    dismiss()
                    if data.savedToPhotos { onOpenGallery() } else { openRecordingsFolder() }
                } label: {
                    Label(data.savedToPhotos ? "Álbum" : "Arquivos", systemImage: data.savedToPhotos ? "photo.on.rectangle" : "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            HStack(spacing: 10) {
                // Gravou errado: apaga o take inteiro (o iOS confirma e manda para "Apagados recentemente").
                Button(role: .destructive) {
                    deleteTake()
                } label: {
                    Label(data.items.count > 1 ? "Apagar take" : "Apagar", systemImage: "trash")
                        .frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.bordered)
                .disabled(deleting)
                Button {
                    dismiss()
                } label: {
                    Text("Fechar").font(.headline).frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.bordered)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: Binding(get: { viewing.map { IdentifiedURL(url: $0) } },
                             set: { viewing = $0?.url })) { item in
            MediaViewer(url: item.url)
        }
    }
}

/// Mostra o tamanho real do arquivo (ex.: 9:16 · 1080×1920 · 24 MB).
struct FileInfoText: View {
    let item: ReviewItem
    @State private var text = ""

    var body: some View {
        Text(text.isEmpty ? item.format : text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .task(id: item.url) {
                let url = item.url, isVideo = item.isVideo, format = item.format
                text = await Task.detached(priority: .utility) {
                    FileInfoText.describe(url: url, isVideo: isVideo, format: format)
                }.value
            }
    }

    static func describe(url: URL, isVideo: Bool, format: String) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        var dims = ""
        if isVideo {
            let asset = AVURLAsset(url: url)
            if let track = asset.tracks(withMediaType: .video).first {
                let r = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
                dims = "\(Int(abs(r.width)))×\(Int(abs(r.height)))"
            }
        } else if let image = UIImage(contentsOfFile: url.path) {
            dims = "\(Int(image.size.width * image.scale))×\(Int(image.size.height * image.scale))"
        }
        return [format, dims, size].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
