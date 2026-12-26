import CoreImage
import PhotosUI
import SwiftUI

/// Ajustes › Minhas LUTs: ver, importar, renomear e apagar as LUTs importadas. As do app não aparecem aqui.
struct LutsView: View {
    @ObservedObject var purchases: Purchases

    @State private var luts: [Lut] = []
    @State private var loading = true
    @State private var thumbs: [String: UIImage] = [:]
    /// Foto usada na prévia e a mesma foto com a LUT escolhida.
    @State private var photo: UIImage?
    @State private var graded: UIImage?
    @State private var shown: String?
    @State private var comparing = false
    @State private var picked: PhotosPickerItem?
    @State private var ownPhoto = LutPreviewPhoto.isCustom

    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var deleting: [Lut] = []
    @State private var renaming: Lut?
    @State private var newName = ""
    @State private var showImporter = false
    @State private var importing = false
    @State private var showPaywall = false
    @State private var message: String?

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 12, alignment: .top)]
    private var current: Lut? { luts.first { $0.id == shown } }

    var body: some View {
        VStack(spacing: 0) {
            preview
            ScrollView {
                if !loading && luts.isEmpty {
                    empty
                } else {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(luts) { tile($0) }
                    }
                    .padding(16)
                }
            }
            bottomBar
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !luts.isEmpty {
                    Button(selecting ? "Pronto" : "Selecionar") {
                        selecting.toggle()
                        selection = []
                    }
                }
            }
        }
        .task {
            photo = await LutPreviewPhoto.load()
            luts = await Task.detached(priority: .userInitiated) { LutLibrary.imported() }.value
            if shown == nil { shown = luts.first?.id }
            loading = false
            await makeThumbs(luts)
        }
        .task(id: shown) { await grade() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task { await usePhoto(item) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .fullScreenCover(isPresented: $showPaywall) { PaywallView(purchases: purchases) }
        .alert(deleting.count == 1 ? "Apagar esta LUT?" : "Apagar \(deleting.count) LUTs?",
               isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
               presenting: deleting) { list in
            Button("Apagar", role: .destructive) { remove(list) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Os vídeos e as fotos já salvos continuam com a cor, mas ela não poderá mais ser ajustada pelo FlowTake.")
        }
        .alert("Renomear LUT", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { lut in
            TextField("Nome", text: $newName)
            Button("Salvar") { rename(lut) }
            Button("Cancelar", role: .cancel) {}
        }
        .alert("Minhas LUTs", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var title: String {
        guard selecting else { return "Minhas LUTs" }
        return selection.count == 1 ? "1 selecionada" : "\(selection.count) selecionadas"
    }

    // MARK: Prévia

    private var preview: some View {
        VStack(spacing: 6) {
            ZStack {
                Color.black
                if let image = comparing ? photo : (graded ?? photo) {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .frame(height: 220)
            .overlay(alignment: .topLeading) {
                if comparing {
                    Text("Original")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(10)
                }
            }
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 60, maximumDistance: 200) {} onPressingChanged: { comparing = $0 }
            .accessibilityElement()
            .accessibilityLabel(current.map { "Prévia da LUT \($0.name)" } ?? "Foto da prévia")
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(current?.name ?? "Foto original").font(.subheadline.weight(.semibold)).lineLimit(1)
                    if current != nil {
                        Text("Segure a imagem para ver o original").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if ownPhoto {
                    Menu {
                        // O seletor de fotos não abre de dentro de um menu: aqui só volta à foto do app.
                        Button("Usar a foto do FlowTake") { resetPhoto() }
                    } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                    .accessibilityLabel("Voltar à foto do FlowTake")
                }
                PhotosPicker(selection: $picked, matching: .images) {
                    Text("Trocar foto").font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 16)
            Divider()
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.filters").font(.scaled(36)).foregroundStyle(.secondary)
            Text("Nenhuma LUT importada").font(.headline)
            Text("Toque em Importar e escolha os arquivos .cube no app Arquivos. Se vieram num .zip, toque nele em Arquivos antes, para abrir.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 30)
        .padding(.top, 36)
    }

    // MARK: Lista

    private func tile(_ lut: Lut) -> some View {
        let marked = selection.contains(lut.id), on = !selecting && shown == lut.id
        return Button {
            // Escolhendo várias, a prévia acompanha a última tocada.
            shown = lut.id
            guard selecting else { return }
            if marked { selection.remove(lut.id) } else { selection.insert(lut.id) }
        } label: {
            VStack(spacing: 6) {
                Color.secondary.opacity(0.15)
                    .aspectRatio(1.5, contentMode: .fit)
                    .overlay { if let image = thumbs[lut.id] { Image(uiImage: image).resizable().scaledToFill() } }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(on || marked ? Color.dcAmber : .clear, lineWidth: 2.5))
                    .overlay(alignment: .topTrailing) {
                        if selecting {
                            Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(marked ? Color.black : Color.white, marked ? Color.dcAmber : Color.white)
                                .shadow(radius: 2)
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if lut.expectsLog {
                            Text("LOG")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 4)
                                .background(Color.dcFocus, in: RoundedRectangle(cornerRadius: 3))
                                .padding(5)
                        }
                    }
                Text(lut.name)
                    .font(.scaled(12, weight: on ? .bold : .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { newName = lut.name; renaming = lut } label: { Label("Renomear", systemImage: "pencil") }
            Button(role: .destructive) { deleting = [lut] } label: { Label("Apagar", systemImage: "trash") }
        }
        .accessibilityLabel(lut.name)
        .accessibilityAddTraits(on || marked ? .isSelected : [])
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                if selecting {
                    let all = selection.count == luts.count
                    Button(all ? "Limpar" : "Todas") { selection = all ? [] : Set(luts.map(\.id)) }
                        .frame(minHeight: 44)
                    Spacer()
                    if selection.count == 1, let lut = luts.first(where: { selection.contains($0.id) }) {
                        Button("Renomear") { newName = lut.name; renaming = lut }.frame(minHeight: 44)
                        Spacer()
                    }
                    Button(role: .destructive) { deleting = luts.filter { selection.contains($0.id) } } label: {
                        Label(selection.isEmpty ? "Apagar" : "Apagar \(selection.count)", systemImage: "trash").frame(minHeight: 44)
                    }
                    .tint(.red)
                    .disabled(selection.isEmpty)
                } else {
                    Button {
                        if purchases.hasEverything { showImporter = true } else { showPaywall = true }
                    } label: {
                        Group {
                            if importing {
                                ProgressView().tint(.black)
                            } else {
                                Label("Importar LUTs", systemImage: purchases.hasEverything ? "plus" : "lock.fill")
                            }
                        }
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.dcAmber))
                    }
                    .buttonStyle(.plain)
                    .disabled(importing)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    // MARK: Ações

    private func grade() async {
        guard let lut = current, let base = photo?.cgImage else { graded = nil; return }
        let image = await LutThumbs.make([lut], from: base)[lut.id]
        guard !Task.isCancelled else { return }
        graded = image
    }

    private func makeThumbs(_ list: [Lut]) async {
        guard let photo, let small = LutPreviewPhoto.upright(photo, longSide: 360)?.cgImage else { return }
        thumbs.merge(await LutThumbs.make(list, from: small)) { $1 }
        if graded == nil { await grade() }
    }

    private func usePhoto(_ item: PhotosPickerItem) async {
        defer { picked = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
              let ready = LutPreviewPhoto.save(image) else {
            message = "Não consegui abrir esta foto."
            return
        }
        ownPhoto = true
        await change(to: ready)
    }

    private func resetPhoto() {
        LutPreviewPhoto.reset()
        ownPhoto = false
        Task { await change(to: await LutPreviewPhoto.load()) }
    }

    private func change(to image: UIImage?) async {
        photo = image
        await grade()
        await makeThumbs(luts)
    }

    private func importFiles(_ urls: [URL]) {
        importing = true
        Task {
            let result = await LutLibrary.add(urls)
            luts = LutLibrary.sorted(luts + result.added)
            if let first = result.added.first { shown = first.id }
            importing = false
            message = result.notes
            await makeThumbs(result.added)
        }
    }

    private func rename(_ lut: Lut) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != lut.name else { return }
        do {
            let new = try LutLibrary.rename(lut, to: name)
            luts = LutLibrary.sorted(luts.map { $0.id == lut.id ? new : $0 })
        } catch {
            log("ERRO ao renomear LUT: \(error.localizedDescription)")
            message = "Não consegui renomear: \(error.localizedDescription)."
        }
    }

    private func remove(_ list: [Lut]) {
        list.forEach(LutLibrary.remove)
        let gone = Set(list.map(\.id))
        luts.removeAll { gone.contains($0.id) }
        selection.subtract(gone)
        if let shown, gone.contains(shown) { self.shown = luts.first?.id }
        if luts.isEmpty { selecting = false }
    }
}

/// Aplica cada LUT numa imagem pequena.
enum LutThumbs {
    private static let context = CIContext()

    static func make(_ luts: [Lut], from image: CGImage) async -> [String: UIImage] {
        await Task.detached(priority: .userInitiated) { () -> [String: UIImage] in
            let base = CIImage(cgImage: image)
            var out: [String: UIImage] = [:]
            for lut in luts {
                if let made = context.createCGImage(LutFilter(lut.cube).apply(base), from: base.extent) {
                    out[lut.id] = UIImage(cgImage: made)
                }
            }
            return out
        }.value
    }
}

/// Foto da prévia: a do app (origem e licença em docs/LUTS.md) ou uma escolhida pela pessoa.
enum LutPreviewPhoto {
    private static var file: URL { AppFolders.privada.appendingPathComponent("PreviaLUT.jpg") }

    static var isCustom: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func load() async -> UIImage? {
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) { return image }
        return UIImage(named: "PreviaLUT")
    }

    static func save(_ image: UIImage) -> UIImage? {
        guard let ready = upright(image, longSide: 1200), let data = ready.jpegData(compressionQuality: 0.9) else { return nil }
        try? data.write(to: file, options: .atomic)
        return ready
    }

    static func reset() { try? FileManager.default.removeItem(at: file) }

    /// Reduz e deixa em pé: o Core Image ignora o giro guardado na foto.
    static func upright(_ image: UIImage, longSide: CGFloat) -> UIImage? {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let k = min(1, longSide / longest)
        let size = CGSize(width: max(1, (image.size.width * k).rounded()), height: max(1, (image.size.height * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
