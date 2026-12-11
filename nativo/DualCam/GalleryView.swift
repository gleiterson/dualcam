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
        .task(id: asset.localIdentifier) {
            image = await PhotoLibrary.thumbnail(for: asset, side: side)
        }
    }
}

/// Abre um vídeo ou foto do álbum.
struct AssetViewer: View {
    let asset: PHAsset
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var image: UIImage?
    @State private var shareURL: URL?
    @State private var marks: [Double] = []
    @State private var sibling: PHAsset?
    @State private var pendingJob: ClipMaker.Job?
    @State private var askBoth = false
    @State private var working = false
    @State private var resultText: String?
    @State private var showCuts = false
    @AppStorage("flowtake.cutMargin") private var cutMargin = true
    @AppStorage("flowtake.cutAfter") private var cutAfter = false
    @State private var tint: Color = .dcAmber   // azul se o vídeo veio da faixa
    @State private var chosenJob: ClipMaker.Job?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if asset.mediaType == .video {
                    if let player {
                        VStack(spacing: 8) {
                            VideoPlayer(player: player)
                            HStack(spacing: 0) {
                                if !marks.isEmpty { cutMenu.padding(.leading, 16) }
                                MarkerChips(markers: marks, tint: tint) { t in
                                    player.seek(to: MarkerChips.seekTime(for: t))
                                    player.play()
                                }
                            }
                        }
                        .overlay {
                            if working {
                                ZStack {
                                    Color.black.opacity(0.5).ignoresSafeArea()
                                    VStack(spacing: 10) {
                                        ProgressView().controlSize(.large).tint(.white)
                                        Text("Cortando…").foregroundStyle(.white)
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
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    if let shareURL {
                        ShareLink(item: shareURL) { Image(systemName: "square.and.arrow.up") }
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .task {
            if asset.mediaType == .video {
                if let name = PHAssetResource.assetResources(for: asset).first?.originalFilename {
                    tint = MarkerStore.color(forFilename: name)
                    marks = MarkerStore.markers(forFilename: name)
                    if !marks.isEmpty { sibling = await Self.findSibling(of: asset, name: name) }
                }
                if let item = await PhotoLibrary.playerItem(for: asset) {
                    let p = AVPlayer(playerItem: item)
                    if let first = marks.first { _ = await p.seek(to: MarkerChips.seekTime(for: first)) }
                    player = p
                    p.play()
                }
            } else {
                image = await PhotoLibrary.fullImage(for: asset)
            }
            shareURL = await PhotoLibrary.exportFile(for: asset)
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
                .confirmationDialog("Cortar qual vídeo?", isPresented: $askBoth, titleVisibility: .visible) {
            Button("Só este (\(Self.format(asset)))") { if let job = pendingJob { run(job, both: false) } }
            if let sibling {
                Button("Este e o \(Self.format(sibling)) também") { if let job = pendingJob { run(job, both: true) } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os cortes viram vídeos novos no álbum. O original não muda.")
        }
        .alert("Cortes", isPresented: Binding(get: { resultText != nil }, set: { if !$0 { resultText = nil } })) {
            Button("OK") {}
        } message: {
            Text(resultText ?? "")
        }
    }

    // MARK: Cortes nas marcas

    private var cutMenu: some View {
        Button {
            showCuts = true
        } label: {
            Image(systemName: "scissors")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 40, height: 32)
                .background(Capsule().fill(tint))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cortar nas marcas")
        .disabled(working)
    }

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
                    Picker("Clipe de uma marca pega", selection: $cutAfter) {
                        Text("Antes da marca").tag(false)
                        Text("Depois da marca").tag(true)
                    }
                    .pickerStyle(.segmented)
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
                Section {
                    cutRow("Dividir o vídeo nas marcas", detail: "\(marks.count + 1) partes", icon: "square.split.2x1") {
                        chosenJob = .split
                    }
                } footer: {
                    Text("Corta exatamente nas marcas, sem margem de \(secs) s.")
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
        if sibling != nil { askBoth = true } else { run(job, both: false) }
    }

    private func run(_ job: ClipMaker.Job, both: Bool) {
        guard !working else { return }
        working = true
        player?.pause()
        // Margem só quando ligada; dividir nas marcas nunca usa margem.
        let seconds = cutMargin ? Double(SettingsStore.saved().clipSeconds) : 0
        var sources = [asset]
        if both, let sibling { sources.append(sibling) }
        Task {
            var perSource: [[URL]] = []
            for src in sources {
                guard let url = await PhotoLibrary.exportFile(for: src) else { continue }
                let ranges = ClipMaker.ranges(for: job, markers: marks, duration: src.duration, seconds: seconds)
                perSource.append(await ClipMaker.cut(url, ranges: ranges, job: job))
            }
            // Agrupa o mesmo trecho dos dois formatos (a galeria mostra como um take).
            let count = perSource.map(\.count).max() ?? 0
            let groups = (0..<count).map { i in perSource.compactMap { i < $0.count ? $0[i] : nil } }
            let total = groups.reduce(0) { $0 + $1.count }
            var message: String
            if total == 0 {
                message = "Não consegui cortar este vídeo (veja os logs)."
            } else {
                do {
                    try await PhotoLibrary.saveClips(groups)
                    message = total == 1 ? "1 vídeo novo salvo no álbum FlowTake." : "\(total) vídeos novos salvos no álbum FlowTake."
                } catch {
                    log("ERRO ao salvar cortes: \(error.localizedDescription)")
                    message = "Não consegui salvar os cortes no Fotos."
                }
            }
            groups.flatMap { $0 }.forEach { try? FileManager.default.removeItem(at: $0) }
            working = false
            resultText = message
        }
    }

    private static func format(_ a: PHAsset) -> String {
        a.pixelHeight > a.pixelWidth ? "9:16" : "16:9"
    }

    /// O outro formato do mesmo take (mesmo nome-base de arquivo).
    private static func findSibling(of asset: PHAsset, name: String) async -> PHAsset? {
        let key = MarkerStore.key(forFilename: name)
        let id = asset.localIdentifier
        return await Task.detached(priority: .userInitiated) {
            PhotoLibrary.fetchAssets().first { other in
                guard other.localIdentifier != id, other.mediaType == .video,
                      let n = PHAssetResource.assetResources(for: other).first?.originalFilename else { return false }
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
    let onChange: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !store.hasAccess {
                    VStack(spacing: 12) {
                        Image(systemName: "lock.shield").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Para ver as gravações aqui, libere o acesso às fotos.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Button("Abrir Ajustes do iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                    .padding()
                } else if store.takes.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Nenhuma gravação no álbum FlowTake ainda.").foregroundStyle(.secondary)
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
                AssetViewer(asset: item.asset)
            }
            .sheet(isPresented: Binding(get: { !sharing.isEmpty }, set: { if !$0 { sharing = [] } })) {
                ShareSheet(items: sharing)
            }
        }
        .task { await store.reload() }
        .tint(Color.dcAmber)
    }

    private func takeRow(_ take: Take) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(take.date, format: .dateTime.day().month().hour().minute())
                    .font(.subheadline.weight(.semibold))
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
                    Button {
                        viewing = IdentifiedAsset(asset: asset)
                    } label: {
                        AssetThumbnail(asset: asset)
                            .frame(width: vertical ? 72 : 128, height: vertical ? 128 : 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(alignment: .bottomLeading) {
                                Text("\(vertical ? "9:16" : "16:9") · \(min(asset.pixelWidth, asset.pixelHeight))p")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 4)
                                    .background(vertical ? Color.dcAmber : Color.dcCyan, in: RoundedRectangle(cornerRadius: 3))
                                    .padding(4)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Button {
                    share(take)
                } label: {
                    if preparingShare == take.id {
                        ProgressView().frame(maxWidth: 90)
                    } else {
                        Label("Enviar", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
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

    private func share(_ take: Take) {
        preparingShare = take.id
        Task {
            var urls: [URL] = []
            for asset in take.sorted {
                if let url = await PhotoLibrary.exportFile(for: asset) { urls.append(url) }
            }
            preparingShare = nil
            sharing = urls
        }
    }
}

/// Folha de compartilhamento do iOS (WhatsApp, AirDrop, Salvar em Arquivos…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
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
                                .frame(width: vertical ? 120 : 190, height: vertical ? 213 : 107)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .center) {
                                    if item.isVideo {
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 34))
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
                ShareLink(items: data.items.map(\.url)) {
                    Label("Enviar", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    dismiss()
                    if data.savedToPhotos { onOpenGallery() } else { openPhotosApp() }
                } label: {
                    Label(data.savedToPhotos ? "Álbum" : "Fotos", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Button {
                dismiss()
            } label: {
                Text("Fechar").font(.headline).frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.dcAmber)
            .foregroundStyle(.black)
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
