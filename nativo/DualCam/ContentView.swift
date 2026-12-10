import SwiftUI
import AVFoundation

struct ContentView: View {
    @StateObject private var engine = CameraEngine()
    @StateObject private var store = SettingsStore()
    @StateObject private var motion = MotionLevel()

    @State private var showSettings = false
    @State private var showGallery = false
    @State private var showPro = false
    @State private var proTab: ProTab = .ev
    @State private var bandLocked = false
    @State private var showHint = false

    private var settings: CaptureSettings { store.value }
    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let vfHeight = min(width * 16.0 / 9.0, geo.size.height)
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()

                viewfinder(width: width, height: vfHeight)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showPro && !engine.isRecording {
                        ProPanel(engine: engine, store: store, tab: $proTab) {
                            withAnimation(.spring(duration: 0.3)) { showPro = false }
                        }
                        .padding(.horizontal, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        bottomControls
                    }
                }

                if let message = engine.statusMessage {
                    Toast(text: message)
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
            await engine.start(settings: store.value)
            motion.start()
        }
        .onChange(of: store.value) { _, newValue in
            engine.apply(newValue)
        }
        .onChange(of: engine.isRecording) { _, recording in
            if recording {
                showPro = false
                if settings.mode != .vertical {
                    showHint = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { showHint = false }
                }
            } else {
                bandLocked = false
                showHint = false
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(store: store, engine: engine)
        }
        .sheet(isPresented: $showGallery) {
            GalleryView { engine.refreshThumbnail() }
        }
        .sheet(item: $engine.review) { data in
            ReviewView(data: data) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showGallery = true }
            }
        }
    }

    // MARK: Visor

    private func viewfinder(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Color.black

            CameraPreview(session: engine.session, configVersion: engine.configVersion)
                .overlay {
                    ViewfinderOverlay(
                        layout: layout,
                        pan: $engine.pan,
                        mode: settings.mode,
                        resolution: settings.resolution,
                        isRecording: engine.isRecording,
                        bandLocked: bandLocked,
                        showGrid: settings.grid,
                        zebra: settings.zebra ? engine.zebraImage : nil,
                        showLevel: settings.level && motion.isUpright,
                        levelAngle: motion.angle,
                        mirrored: engine.position == .front
                    ) { point in
                        engine.focus(at: point)
                    }
                }
                .aspectRatio(layout.displayAspect, contentMode: .fit)
                .frame(width: width)
                .frame(maxHeight: height, alignment: .top)

            VStack(spacing: 10) {
                if engine.isRecording { recordingBar } else { topBar }
                HStack(alignment: .top) {
                    if settings.histogram && !engine.histogram.isEmpty {
                        HistogramView(bins: engine.histogram)
                    }
                    Spacer()
                    if engine.isRecording, settings.mode == .dual, let mini = engine.miniPreview {
                        miniPreview(mini)
                    }
                }
                Spacer()
                if showHint {
                    Text("Arraste a faixa azul para reenquadrar")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glass()
                        .padding(.bottom, 230)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if !engine.isRecording && !showPro {
                shortcuts
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
                    .padding(.bottom, 140)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var topBar: some View {
        HStack {
            RoundIconButton(systemName: engine.torchOn ? "bolt.fill" : "bolt.slash.fill", size: 40, active: engine.torchOn) {
                if engine.caps.hasTorch { engine.toggleTorch() } else { engine.flash("Lanterna indisponível nesta câmera") }
            }
            .opacity(engine.caps.hasTorch ? 1 : 0.45)
            Spacer()
            formatPill
            Spacer()
            RoundIconButton(systemName: "gearshape.fill", size: 40) { showSettings = true }
        }
    }

    private var formatPill: some View {
        Button {
            showSettings = true
        } label: {
            HStack(spacing: 8) {
                Text(settings.resolution.rawValue)
                Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 12)
                Text("\(settings.fps)")
                Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 12)
                Text(settings.codec.rawValue)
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
            AudioMeter(level: settings.microphone ? engine.audioLevel : 0)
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
            thermalPill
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

    private func miniPreview(_ image: CGImage) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(width: 128)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.dcCyan, lineWidth: 1.5))
            Text("saída 16:9 ao vivo")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.8))
        }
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
                ShortcutTile(title: "AE/AF", value: engine.manual.aeafLocked ? "Trav." : "Auto",
                             active: engine.manual.aeafLocked) {
                    engine.toggleAEAFLock()
                }
            }
            ShortcutTile(title: "PRO", value: "ajustes") {
                openPro(nil)
            }
        }
    }

    private func openPro(_ tab: ProTab?) {
        if let tab { proTab = tab }
        withAnimation(.spring(duration: 0.3)) { showPro = true }
    }

    // MARK: Controles de baixo

    private var bottomControls: some View {
        VStack(spacing: 14) {
            if engine.caps.zoomStops.count > 1 {
                ZoomPills(stops: engine.caps.zoomStops, current: engine.zoomLabel) { engine.setZoom($0) }
            }
            if !engine.isRecording {
                ModePicker(mode: settings.mode) { m in
                    store.value.mode = m
                }
            }
            if engine.isRecording { recordingBottomBar } else { idleBottomBar }
        }
        .padding(.bottom, 8)
        .padding(.top, 30)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Gravações")
    }

    private var idleBottomBar: some View {
        HStack {
            galleryButton
            Spacer()
            RecordButton(isRecording: false, isPhoto: settings.mode == .photo) {
                if settings.mode == .photo {
                    engine.takePhoto(mode: .dual)
                } else {
                    engine.startRecording()
                }
            }
            .disabled(engine.isBusy)
            Spacer()
            RoundIconButton(systemName: "arrow.triangle.2.circlepath.camera.fill") {
                engine.toggleCamera()
            }
        }
        .padding(.horizontal, 30)
    }

    private var recordingBottomBar: some View {
        HStack {
            RoundIconButton(systemName: "camera.fill") {
                engine.takePhoto(mode: settings.mode == .photo ? .dual : settings.mode)
                engine.flash("Foto guardada")
            }
            Spacer()
            RecordButton(isRecording: true, isPhoto: false) {
                engine.stopRecording()
            }
            .disabled(engine.isBusy)
            Spacer()
            RoundIconButton(systemName: bandLocked ? "lock.fill" : "lock.open.fill", active: bandLocked) {
                bandLocked.toggle()
                engine.flash(bandLocked ? "Faixa 16:9 travada" : "Faixa 16:9 livre")
            }
            .opacity(settings.mode == .vertical ? 0.3 : 1)
            .disabled(settings.mode == .vertical)
        }
        .padding(.horizontal, 30)
    }
}
