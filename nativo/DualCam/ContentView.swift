import SwiftUI
import AVFoundation
import StoreKit

struct ContentView: View {
    @StateObject private var engine = CameraEngine()
    @StateObject private var store = SettingsStore()
    @StateObject private var motion = MotionLevel()
    @EnvironmentObject private var purchases: Purchases
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    /// Mudança de acesso (ex.: fim do teste) que chegou durante uma gravação: aplica ao parar.
    @State private var accessChangedWhileRecording = false
    @State private var showPaywall = false
    @AppStorage("flowtake.paywallSeen") private var paywallSeen = false
    @AppStorage("flowtake.onboarded") private var onboarded = false
    @AppStorage("flowtake.bandHints") private var bandHints = 0
    @State private var showIntro = false
    @State private var shutterFlash = false
    @ObservedObject private var launch = LaunchAction.shared

    @State private var showSettings = false
    @State private var showGallery = false
    @State private var pinchStart: CGFloat?
    @State private var showPro = false
    @State private var proTab: ProTab = .ev
    @State private var bandLocked = false
    @State private var showHint = false
    @State private var minutesLeft: Int?

    private var settings: CaptureSettings { store.value }
    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }
    /// Ícones acompanham o aparelho; os recortes ficam travados na orientação do início da gravação.
    private var iconOrientation: HoldOrientation { motion.orientation }
    private var cropOrientation: HoldOrientation { engine.isRecording ? engine.recordingOrientation : motion.orientation }

    var body: some View {
        GeometryReader { geo in
            // Visor com margem nas laterais: as bordas do que é gravado ficam todas visíveis.
            let width = geo.size.width - 2 * Self.sideMargin
            let vfHeight = min(width * 16.0 / 9.0, geo.size.height)
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()

                viewfinder(width: width, height: vfHeight)
                    .padding(.top, 2)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showPro && !engine.isRecording {
                        ProPanel(engine: engine, store: store, tab: $proTab) {
                            withAnimation(.spring(duration: 0.3)) { showPro = false }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    bottomControls
                }

                if engine.cameraDenied {
                    CameraPermissionView()
                }

                if let message = engine.statusMessage {
                    Toast(text: message)
                        .followsDevice(iconOrientation)
                        .padding(.top, 70)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: engine.statusMessage)
        .animation(.easeInOut(duration: 0.2), value: engine.isRecording)
        .task {
            motion.start()
            // Primeira abertura: a introdução vem antes dos pedidos de câmera e microfone.
            if onboarded { await startCamera() } else { showIntro = true }
        }
        .fullScreenCover(isPresented: $showIntro) {
            OnboardingView {
                onboarded = true
                showIntro = false
                Task { await startCamera() }
            }
        }
        .onChange(of: store.value) { _, newValue in
            // Com os Ajustes abertos, a câmera só é reconfigurada quando eles fecham:
            // reconfigurar a cada toque travava a tela e "devolvia" a escolha (ex.: fps).
            if !showSettings { engine.apply(newValue) }
            updateMinutes()
        }
        .onChange(of: showSettings) { _, open in
            engine.setMiniPaused(open)
            if !open { engine.apply(store.value) }
        }
        .onChange(of: covered) { _, hidden in motion.level.paused = hidden }
        .onChange(of: engine.bufferSize) { _, _ in updateMinutes() }
        .onChange(of: engine.wantsReview) { _, _ in askReviewIfReady() }
        .onChange(of: autoFrameActive, initial: true) { _, on in
            engine.setAutoFrame(on, orientation: cropOrientation)
        }
        .onChange(of: cropOrientation) { _, orientation in
            engine.setAutoFrame(autoFrameActive, orientation: orientation)
        }
        .onChange(of: engine.review == nil) { _, _ in askReviewIfReady() }
        .onChange(of: engine.isRecording) { _, recording in
            if recording {
                showPro = false
                showHint = false
            } else {
                bandLocked = false
                showHint = false
                if accessChangedWhileRecording {
                    accessChangedWhileRecording = false
                    checkAccess(firstLook: false)
                    if purchases.access == .trialEnded { showPaywall = true }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { updateMinutes() }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(store: store, engine: engine, purchases: purchases)
        }
        .fullScreenCover(isPresented: $showPaywall) {
            PaywallView(purchases: purchases)
        }
        // Primeira vez (ou teste acabou): mostra a tela de acesso uma vez.
        .onChange(of: purchases.loading) { _, loading in
            if !loading && engine.isRunning { checkAccess(firstLook: true) }
        }
        .onChange(of: purchases.access) { old, new in
            // Nunca mexe no modo nem abre o paywall no meio de um take.
            if engine.isRecording {
                accessChangedWhileRecording = true
                return
            }
            checkAccess(firstLook: false)
            if case .trial = old, new == .trialEnded { showPaywall = true }
            // Começou o teste: já deixa no Dual, que é o que o app tem de melhor.
            if old == .notStarted, case .trial = new {
                store.value.mode = .dual
                engine.flash("Dual liberado: cada take gera 9:16 + 16:9")
            }
        }
        .onChange(of: launch.pending) { _, _ in handleLaunchAction() }
        .onChange(of: scenePhase) { _, phase in
            // Voltou dos Ajustes do iPhone com a câmera liberada: liga sem precisar reabrir o app.
            if phase == .active, engine.cameraDenied {
                Task { await engine.start(settings: store.value) }
            }
        }
        .sheet(isPresented: $showGallery) {
            GalleryView { engine.refreshThumbnail() }
        }
        .sheet(item: $engine.review, onDismiss: { engine.reviewClosed() }) { data in
            ReviewView(data: data) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showGallery = true }
            }
        }
    }

    // MARK: Acesso

    /// Sem teste/compra só o 9:16 grava. Na primeira abertura mostra a tela de acesso.
    private func checkAccess(firstLook: Bool) {
        if !purchases.allows(settings.mode) { store.value.mode = .vertical }
        // A tela de acesso só aparece depois da introdução e com a câmera já ligada.
        if firstLook, onboarded, !engine.cameraDenied, !paywallSeen, !purchases.hasEverything, !Purchases.isSideload {
            paywallSeen = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                guard !engine.isRecording else { return }
                showPaywall = true
            }
        }
    }

    /// Liga a câmera; depois mostra a dica da faixa (3 primeiras vezes) e confere o acesso.
    private func startCamera() async {
        await engine.start(settings: store.value)
        engine.refreshThumbnail()
        updateMinutes()
        guard !engine.cameraDenied else { return }
        if bandHints < 3 && bandRecorded && settings.mode != .photo {
            bandHints += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                guard !engine.isRecording else { return }
                showHint = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { showHint = false }
            }
        }
        if !purchases.loading { checkAccess(firstLook: true) }
        handleLaunchAction()
    }

    /// "Gravar com o FlowTake" (Botão de Ação, Atalhos, Siri): começa a gravar assim que a câmera estiver pronta.
    private func handleLaunchAction() {
        guard launch.pending == .record, onboarded, engine.isRunning, !engine.cameraDenied else { return }
        launch.pending = nil
        guard !engine.isRecording else { return }
        showSettings = false
        showGallery = false
        showPaywall = false
        engine.review = nil
        if settings.mode == .photo { store.value.mode = purchases.allows(.dual) ? .dual : .vertical }
        log("Atalho: gravar ao abrir")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard !engine.isRecording, !engine.isBusy else { return }
            engine.startRecording(orientation: motion.orientation)
        }
    }

    // MARK: Ações

    /// Volume +: grava/para (e tira foto no modo Foto), como na Câmera do iPhone. Volume −: igual, mas gravando marca o momento.
    private func hardwareButton(secondary: Bool) {
        if secondary && engine.isRecording {
            engine.addMarker()
        } else {
            mainAction()
        }
    }

    private func mainAction() {
        guard !engine.isBusy, !showSettings, !showGallery, !showPaywall, !engine.cameraDenied,
              engine.review == nil else { return }
        if engine.isRecording {
            engine.stopRecording()
        } else if settings.mode == .photo {
            flashShutter()
            engine.takePhoto(mode: .dual, orientation: motion.orientation)
        } else {
            engine.startRecording(orientation: motion.orientation)
        }
    }


    private func flashShutter() {
        shutterFlash = true
        withAnimation(.easeOut(duration: 0.18).delay(0.06)) { shutterFlash = false }
    }

    /// Outra tela cobre o visor: rastreio e nível param, e a rolagem fica livre.
    private var covered: Bool { showSettings || showGallery }

    /// A faixa segue a pessoa: ligado nos Ajustes, faixa em uso e destravada, fora do painel Pro.
    private var autoFrameActive: Bool {
        settings.autoFrame && bandRecorded && !bandLocked && settings.mode != .photo && !covered
    }

    /// Pede avaliação depois de um take salvo, sem atrapalhar a revisão nem uma gravação.
    private func askReviewIfReady() {
        guard engine.wantsReview, engine.review == nil, !engine.isRecording, !showPaywall else { return }
        engine.wantsReview = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard !engine.isRecording else { return }
            requestReview()
            log("Pedido de avaliação enviado ao iOS")
        }
    }

    private func updateMinutes() {
        minutesLeft = engine.remainingMinutes(settings: store.value)
    }

    // MARK: Visor

    private func viewfinder(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Color.black

            CameraPreview(engine: engine, configVersion: engine.configVersion, onHardwareButton: hardwareButton)
                .overlay {
                    switchCover
                }
                .overlay {
                    // Retorno visual da foto, como na Câmera do iPhone.
                    Color.black.opacity(shutterFlash ? 0.85 : 0)
                        .allowsHitTesting(false)
                }
                .overlay {
                    ViewfinderOverlay(
                        layout: layout,
                        pan: $engine.pan,
                        mode: settings.mode,
                        resolution: settings.resolution,
                        orientation: cropOrientation,
                        isRecording: engine.isRecording,
                        bandLocked: bandLocked,
                        showGrid: settings.grid,
                        showLabels: settings.formatLabels,
                        socialGuide: settings.socialGuide,
                        autoFrame: autoFrameActive,
                        zebra: settings.zebra ? engine.analysis : nil,
                        level: settings.level ? motion.level : nil,
                        mirrored: engine.position == .front,
                        onFocus: { point in engine.focus(atDisplayPoint: point) },
                        onPinch: { scale, ended in
                            if pinchStart == nil { pinchStart = engine.zoomMultiplier }
                            engine.pinchZoom(to: (pinchStart ?? 1) * scale)
                            if ended { pinchStart = nil }
                        },
                        onPanEnded: { store.value.lastPan = Double(engine.pan) },
                        onLockFocus: { point in
                            log("AE/AF: toque longo no visor")
                            engine.lockFocus(atDisplayPoint: point)
                        },
                        aeafLocked: engine.manual.aeafLocked
                    )
                }
                .aspectRatio(layout.displayAspect, contentMode: .fit)
                .frame(width: width)
                .frame(maxHeight: height, alignment: .top)

            VStack(spacing: 10) {
                if engine.isRecording { recordingBar } else { topBar }
                HStack(alignment: .top) {
                    if settings.histogram { HistogramView(feed: engine.analysis) }
                    Spacer()
                }
                Spacer()
                if showHint {
                    Text(cropOrientation.isLandscape ? "Arraste a faixa azul para escolher o 9:16"
                                                     : "Arraste a faixa azul para escolher o 16:9")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glass()
                        .followsDevice(iconOrientation)
                        .padding(.bottom, 230)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if !engine.isRecording && !showPro {
                shortcuts
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 10)
                    .padding(.bottom, 150)
            }

        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: ViewfinderOverlay.cornerRadius, style: .continuous))
        // Câmera: textos crescem com a fonte do iPhone, com limite (o visor tem pouco espaço).
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    static let sideMargin: CGFloat = 8

    /// Na troca de câmera/lente: o último quadro, desfocado, cobre a imagem e some num fade.
    @ViewBuilder
    private var switchCover: some View {
        if let snapshot = engine.switchSnapshot {
            Image(decorative: snapshot, scale: 1)
                .resizable()
                .scaledToFill()
                .scaleEffect(x: engine.switchSnapshotMirrored ? -1 : 1, y: 1)
                .blur(radius: 18, opaque: true)
                .overlay(Color.black.opacity(0.15))
                .clipped()
                .opacity(engine.isSwitching ? 1 : 0)
                .animation(.easeOut(duration: 0.35), value: engine.isSwitching)
                .allowsHitTesting(false)
        }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            RoundIconButton(systemName: engine.torchOn ? "flashlight.on.fill" : "flashlight.off.fill",
                            size: 40, active: engine.torchOn) {
                if engine.caps.hasTorch { engine.toggleTorch() } else { engine.flash("Lanterna indisponível nesta câmera") }
            }
            .followsDevice(iconOrientation)
            .opacity(engine.caps.hasTorch ? 1 : 0.4)
            .accessibilityLabel(engine.torchOn ? "Lanterna, ligada" : "Lanterna, desligada")
            Spacer()
            VStack(spacing: 4) {
                formatPill
                    .accessibilityLabel(settings.mode == .photo ? "Ajustes" : "\(settings.resolution.rawValue), \(settings.fps) quadros por segundo, \(settings.codec.rawValue). Abrir ajustes")
                if engine.micDenied {
                    Label("Sem microfone", systemImage: "mic.slash.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.dcFocus)
                        .shadow(radius: 2)
                }
                if let minutesLeft, settings.mode != .photo {
                    Text(minutesLeft > 600 ? "+10 h livres" : "≈ \(minutesLeft) min livres")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(minutesLeft < 5 ? Color.dcRec : Color.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .shadow(radius: 2)
                }
            }
            Spacer()
            RoundIconButton(systemName: "gearshape.fill", size: 40) { showSettings = true }
                .followsDevice(iconOrientation)
                .accessibilityLabel("Ajustes")
        }
    }

    private var formatPill: some View {
        Button {
            showSettings = true
        } label: {
            HStack(spacing: 8) {
                if settings.mode == .photo {
                    Text("Foto 9:16 + 16:9")
                } else {
                    Text(settings.resolution.rawValue)
                    Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 12)
                    Text("\(settings.fps)")
                    Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 12)
                    Text(settings.codec.rawValue)
                }
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .glass()
        }
        .buttonStyle(.plain)
    }

    private var recordingBar: some View {
        HStack {
            AudioMeter(feed: engine.audio, on: settings.microphone)
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(.white).frame(width: 8, height: 8)
                Text(timeText(engine.elapsed))
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Capsule().fill(Color.dcRec))
            Spacer()
            // Temperatura só aparece quando importa (aquecendo ou perdendo quadros).
            if engine.thermal != "Normal" || engine.droppedFrames > 0 {
                thermalPill
            } else {
                Color.clear.frame(width: 60, height: 34)
            }
        }
    }

    private var thermalPill: some View {
        let text = engine.droppedFrames > 0 ? "\(engine.thermal) · \(engine.droppedFrames) perdidos" : engine.thermal
        return HStack(spacing: 5) {
            Image(systemName: "thermometer.medium")
            Text(text)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(engine.thermal == "Normal" ? Color.white : Color.dcFocus)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .glass()
    }

    private var shortcuts: some View {
        VStack(spacing: 10) {
            ShortcutTile(title: "EV", value: String(format: "%+.1f", engine.manual.ev), active: engine.manual.ev != 0) {
                openPro(.ev)
            }
            if engine.caps.supportsWB {
                ShortcutTile(title: "WB", value: engine.manual.wbAuto ? "Auto" : "\(Int(engine.manual.kelvin))K",
                             active: !engine.manual.wbAuto) {
                    openPro(.wb)
                }
            }
            if engine.caps.supportsLock {
                // Atalho liga/desliga a trava. Como na Câmera do iPhone, também dá para
                // segurar o dedo na imagem para travar naquele ponto; um toque na imagem destrava.
                ShortcutTile(title: "AE/AF", value: engine.manual.aeafLocked ? "Travado" : "Auto",
                             active: engine.manual.aeafLocked) {
                    log("AE/AF: toque no atalho")
                    engine.toggleAEAFLock()
                }
            }
            ShortcutTile(title: "PRO", value: settings.manualLens ? "Manual" : "Auto", active: settings.manualLens) {
                openPro(nil)
            }
        }
        .environment(\.tileOrientation, iconOrientation)
    }

    /// A faixa entra na gravação atual?
    private var bandRecorded: Bool {
        cropOrientation.isLandscape ? settings.mode.recordsVertical : settings.mode.recordsHorizontal
    }

    private func openPro(_ tab: ProTab?) {
        if let tab { proTab = tab }
        withAnimation(.spring(duration: 0.3)) { showPro = true }
    }

    // MARK: Controles de baixo

    private var bottomControls: some View {
        VStack(spacing: 14) {
            if !showPro {
                if engine.macroHint, !engine.isRecording,
                   let macro = engine.caps.zoomStops.first(where: { $0.label == ".5" }) {
                    Button {
                        engine.macroHint = false
                        engine.setZoom(macro)
                    } label: {
                        Label("Muito perto para esta lente · Usar 0,5×", systemImage: "camera.macro")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().fill(Color.dcFocus))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
                if engine.caps.zoomStops.count > 1 {
                    ZoomPills(stops: engine.caps.zoomStops, multiplier: engine.zoomMultiplier,
                              orientation: iconOrientation) { engine.setZoom($0) }
                }
                if !engine.isRecording {
                    ModePicker(mode: settings.mode, locked: purchases.lockedModes) { m in
                        if purchases.allows(m) {
                            store.value.mode = m
                        } else {
                            showPaywall = true
                        }
                    }
                }
            }
            if engine.isRecording { recordingBottomBar } else { idleBottomBar }
        }
        .padding(.bottom, 8)
        .padding(.top, showPro ? 4 : 30)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        // Toques na faixa do menu (entre botões) não chegam ao visor: nada de foco sem querer.
        .contentShape(Rectangle())
        .onTapGesture { }
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .opacity(showPro ? 0 : 1)
        )
    }

    private var galleryButton: some View {
        Button {
            showGallery = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.12))
                if let thumb = engine.lastThumbnail {
                    Image(uiImage: thumb).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle").foregroundStyle(.white)
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.6), lineWidth: 1.5))
            .followsDevice(iconOrientation)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Álbum FlowTake")
    }

    private var idleBottomBar: some View {
        // Três colunas iguais: o botão de gravar fica sempre no centro exato da tela.
        HStack(spacing: 0) {
            galleryButton
                .frame(maxWidth: .infinity, alignment: .leading)
            RecordButton(isRecording: false, isPhoto: settings.mode == .photo) { mainAction() }
                .disabled(engine.isBusy)
            RoundIconButton(systemName: "arrow.triangle.2.circlepath.camera.fill") {
                engine.toggleCamera()
            }
            .followsDevice(iconOrientation)
            .accessibilityLabel("Virar câmera")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 30)
    }

    private var recordingBottomBar: some View {
        // Três colunas iguais: os botões de foto e marca não empurram o botão de gravar do centro.
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                RoundIconButton(systemName: "camera.fill") {
                    flashShutter()
                    engine.takePhoto(mode: settings.mode == .photo ? .dual : settings.mode, orientation: engine.recordingOrientation)
                }
                .followsDevice(iconOrientation)
                .accessibilityLabel("Tirar foto durante a gravação")
                RoundIconButton(systemName: engine.markers.isEmpty ? "bookmark" : "bookmark.fill",
                                active: !engine.markers.isEmpty) {
                    engine.addMarker()
                }
                .overlay(alignment: .topTrailing) {
                    if !engine.markers.isEmpty {
                        Text("\(engine.markers.count)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(Circle().fill(Color.dcAmber))
                            .offset(x: 4, y: -4)
                    }
                }
                .followsDevice(iconOrientation)
                .accessibilityLabel("Marcar este momento")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordButton(isRecording: true, isPhoto: false) { mainAction() }
                .disabled(engine.isBusy)
            RoundIconButton(systemName: bandLocked ? "lock.fill" : "lock.open.fill", active: bandLocked) {
                bandLocked.toggle()
                engine.flash(bandLocked ? "Faixa travada" : "Faixa livre")
            }
            .followsDevice(iconOrientation)
            .opacity(bandRecorded ? 1 : 0.3)
            .disabled(!bandRecorded)
            .accessibilityLabel(bandLocked ? "Destravar faixa" : "Travar faixa")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 30)
    }
}

/// Sem acesso à câmera: explica e leva direto aos Ajustes do iPhone.
struct CameraPermissionView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.dcAmber)
                    .accessibilityHidden(true)
                Text("O FlowTake precisa da câmera")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("Para gravar o 9:16 e o 16:9 ao mesmo tempo, libere o acesso à câmera (e ao microfone, para ter som) nos Ajustes do iPhone.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("Abrir Ajustes").font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.dcAmber)
                .foregroundStyle(.black)
            }
            .padding(.horizontal, 32)
        }
    }
}
