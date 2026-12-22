import AVFoundation
import CoreImage
import Photos
import UIKit
import QuartzCore

final class MiniFeed: ObservableObject {
    @Published var image: CGImage?
}

// MARK: - Tipos publicados para a interface

struct ZoomStop: Identifiable, Equatable {
    let label: String      // ".5", "1", "2"
    let factor: CGFloat    // videoZoomFactor do aparelho
    let multiplier: CGFloat // como o app Câmera mostra (0.5, 1, 2)
    var id: String { label }
}

struct CameraCaps: Equatable {
    var evRange: ClosedRange<Float> = -2...2
    var isoRange: ClosedRange<Float>?
    var shutterRange: ClosedRange<Double>?     // segundos
    var supportsWB = false
    var supportsLens = false
    var supportsLock = false
    var hasTorch = false
    var zoomStops: [ZoomStop] = []
}

struct ManualState: Equatable {
    var ev: Float = 0
    var exposureAuto = true
    var iso: Float = 100
    var shutter: Double = 1.0 / 60.0
    var wbAuto = true
    var kelvin: Float = 5600
    var focusAuto = true
    var lens: Float = 0.5
    var aeafLocked = false
}

struct ReviewItem: Identifiable, Equatable {
    let url: URL
    let isVideo: Bool
    let format: String     // "9:16" ou "16:9"
    var id: URL { url }
}

struct ReviewData: Identifiable, Equatable {
    let id = UUID()
    let items: [ReviewItem]
    let savedToPhotos: Bool
    let message: String
}

/// Qual recorte vai para qual arquivo, decidido no início da gravação.
private struct RecordingPlan {
    let frameIsVertical: Bool       // em pé: o quadro é o 9:16; deitado: o quadro é o 16:9
    let recordFrame: Bool
    let recordBand: Bool
    let angle: CGFloat              // rotação dos arquivos
    let mirror: Bool
    let look: LutFilter?            // LUT gravada no arquivo; nil = imagem limpa
}

enum RecordingFiles {
    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Gravações", isDirectory: true)
        let old = docs.appendingPathComponent("Gravacoes", isDirectory: true)   // nome antigo, sem cedilha
        if FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.moveItem(at: old, to: url)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: date)
    }

    /// "FlowTake_20261210_191200_…" → a data em que o take começou.
    static func date(fromName name: String) -> Date? {
        let parts = name.split(separator: "_")
        guard parts.count >= 3 else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.date(from: "\(parts[1])_\(parts[2])")
    }

    /// Espaço livre em bytes (nil se o iOS não informar).
    static var freeBytes: Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
        return free
    }

    /// Abaixo disto a gravação para: ainda cabe fechar os arquivos.
    static let minimumFreeBytes: Int64 = 500_000_000
}

// MARK: - Motor

/// Uma câmera, um fluxo de imagens, dois recortes, dois arquivos.
final class CameraEngine: NSObject, ObservableObject {

    // Estado publicado (sempre alterado na main thread)
    @Published var bufferSize = CGSize(width: 2160, height: 3840)
    @Published var isRecording = false
    /// PRO manual com objeto perto demais da lente principal: oferece o 0,5× (macro).
    @Published var macroHint = false
    @Published var isBusy = false
    @Published var elapsed: TimeInterval = 0
    /// Marcas da gravação atual (segundos desde o início).
    @Published private(set) var markers: [Double] = []
    private var recordingKey: String?
    @Published var statusMessage: String?
    @Published var position: AVCaptureDevice.Position = .back
    @Published var caps = CameraCaps()
    @Published var manual = ManualState()
    /// AE/AF travado, visto do sessionQueue (impede o "volta ao contínuo" depois de um foco).
    private var lockedOnSession = false
    private var focusGeneration = 0          // main
    private var sessionFocusGen = 0          // sessionQueue
    @Published var zoomLabel = "1"
    @Published var torchOn = false
    @Published var audioLevel: Float = 0
    @Published var thermal = "Normal"
    @Published var histogram: [Float] = []
    @Published var zebraImage: CGImage?
    /// Miniatura ao vivo do outro formato. Fica num objeto próprio para não redesenhar a tela inteira.
    let mini = MiniFeed()
    /// Hora de pedir avaliação (a tela chama o requestReview do SwiftUI).
    @Published var wantsReview = false
    /// Permissões negadas (a tela mostra o aviso certo e o atalho para os Ajustes).
    @Published private(set) var cameraDenied = false
    @Published private(set) var micDenied = false
    @Published var lastThumbnail: UIImage?
    @Published var review: ReviewData?
    @Published var droppedFrames = 0
    @Published var configVersion = 0
    @Published var recordingOrientation: HoldOrientation = .portrait
    /// Troca de câmera/lente em andamento (o visor mostra o último quadro desfocado).
    @Published var isSwitching = false
    /// Zoom atual em "x" do app Câmera (0.5 = ultra-angular, 1 = principal).
    @Published var zoomMultiplier: CGFloat = 1
    @Published var switchSnapshot: CGImage?
    @Published var switchSnapshotMirrored = false
    @Published var pan: CGFloat = 0.5 {
        didSet {
            lock.lock()
            // Com a guia ao vivo, o automático do visor não mexe na posição usada no vídeo.
            if !autoUpdatingPan || !liveGuide { panValue = pan }
            // Arrastou com o dedo: o automático espera um pouco antes de voltar a seguir.
            if !autoUpdatingPan {
                livePan = pan
                manualPanUntil = CACurrentMediaTime() + 2.5
                recordPan(pan, at: Self.hostNow())
            }
            lock.unlock()
        }
    }

    // Enquadramento automático
    private let autoFramer = AutoFramer()
    private var autoFrameOn = false          // protegido por `lock`
    private var manualPanUntil: CFTimeInterval = 0
    private var autoUpdatingPan = false      // main: a mudança de `pan` veio do automático
    private var autoPanPublishCounter = 0
    private var autoLandscape = false         // protegido por `lock`
    private var autoHold: HoldOrientation = .portrait   // protegido por `lock`
    private var lastTrackLog: CFTimeInterval = 0        // dataQueue
    private var bandTravel: CGFloat = 0           // dataQueue: maior passo da faixa (px/quadro), para o log
    private var lastBandY: CGFloat = 0            // dataQueue
    private var captureDrops = 0                  // dataQueue: quadros que a câmera descartou
    private var dropReasons: [String: Int] = [:]  // dataQueue: por que descartou
    private var renderTotal: CFTimeInterval = 0   // dataQueue: tempo para preparar os quadros do take
    private var renderWorst: CFTimeInterval = 0   // dataQueue
    private var renderCount = 0                   // dataQueue
    private var follower = BandFollower()         // dataQueue: faixa do vídeo

    // Guia do visor ao vivo. Com Cinemática/Cinemática+, os quadros do vídeo chegam até ~2 s atrasados
    // e a guia calculada neles andava atrasada no visor. Uma segunda saída, sem estabilização, serve
    // só para a guia; o vídeo continua com o rastreio feito nos próprios quadros dele.
    private let liveOutput = AVCaptureVideoDataOutput()
    private let liveQueue = DispatchQueue(label: "dualcam.live", qos: .userInitiated)
    private let liveFramer = AutoFramer()
    private var liveFollower = BandFollower()     // liveQueue
    private var lastLiveLog: CFTimeInterval = 0   // liveQueue
    private var livePublishCounter = 0            // liveQueue
    private var liveGuide = false                 // protegido por `lock`
    private var livePan: CGFloat = 0.5            // protegido por `lock`

    // LUT ao vivo. O visor da Apple continua embaixo (foco, rotação e troca de câmera não mudam);
    // a imagem com LUT vem da mesma segunda saída da guia, que não atrasa.
    weak var lookView: LiveLookView?
    private var lookCube: LutCube?                // protegido por `lock`
    private var lookIntensity = 1.0               // protegido por `lock`
    private var lookBaked = false                 // protegido por `lock`

    /// `baked`: a cor também vai para o vídeo e a foto; senão, só para o visor. Não muda durante a gravação.
    @MainActor
    func setLook(_ cube: LutCube?, intensity: Double, baked: Bool) {
        guard !isRecording else { return }
        let active = intensity > 0 ? cube : nil
        lookView?.setLook(active, intensity: intensity)
        lock.lock()
        let was = lookCube != nil
        lookCube = active; lookIntensity = intensity; lookBaked = baked
        lock.unlock()
        if was != (active != nil) { sessionQueue.async { self.updateLiveConnection() } }
        log("LUT ao vivo: \(active == nil ? "desligada" : "\(Int(intensity * 100))% • \(baked ? "gravada no vídeo" : "só no visor")")")
    }

    /// Cor que vai para o arquivo; nil = imagem limpa.
    private func bakedLook() -> LutFilter? {
        lock.lock(); let cube = lookBaked ? lookCube : nil; let amount = lookIntensity; lock.unlock()
        return cube.map { LutFilter($0, intensity: amount) }
    }

    /// A segunda saída só trabalha quando a guia ou a LUT precisam dela. sessionQueue.
    private func updateLiveConnection() {
        lock.lock(); let on = liveGuide || lookCube != nil; lock.unlock()
        liveOutput.connection(with: .video)?.isEnabled = on
    }

    /// Liga/desliga o enquadramento automático (só quando a faixa está sendo usada e destravada).
    func setAutoFrame(_ on: Bool, orientation: HoldOrientation) {
        lock.lock()
        let was = autoFrameOn
        autoFrameOn = on; autoLandscape = orientation.isLandscape; autoHold = orientation
        if liveGuide, on != was {
            if on {
                livePan = panValue
            } else {
                // Desligou: a faixa do vídeo fica onde a guia está no visor.
                panValue = livePan
                recordPan(livePan, at: Self.hostNow())
            }
        }
        lock.unlock()
        if on != was {
            autoFramer.reset()
            liveFramer.reset()
            log("Enquadramento automático: \(on ? "ligado" : "desligado")")
        }
    }

    let session = AVCaptureSession()

    // Filas
    private let sessionQueue = DispatchQueue(label: "dualcam.session")
    private let dataQueue = DispatchQueue(label: "dualcam.data", qos: .userInitiated)
    private let saveQueue = DispatchQueue(label: "dualcam.save", qos: .utility)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?           // só no sessionQueue
    private var loggedFormats = Set<String>()
    private var switchStart: CFAbsoluteTime = 0    // medição da troca de câmera
    private func switchElapsed() -> Int { Int((CFAbsoluteTimeGetCurrent() - switchStart) * 1000) }
    private var config = CaptureSettings()         // cópia do sessionQueue
    private var uiSettings = CaptureSettings()     // cópia da main
    private var isStarted = false
    /// A câmera já foi ligada (permissões resolvidas).
    var isRunning: Bool { isStarted }
    private var zoomBase: CGFloat = 1
    private var currentStopLabel = "1"            // só no sessionQueue
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    // MARK: Rotação "em pé" por câmera
    // Cada câmera tem o sensor montado de um jeito (a frontal do iPhone 17 é quadrada e
    // diferente das antigas). Em vez de supor 90°, o coordenador de rotação da Apple diz
    // o ângulo certo para cada câmera; preview e quadros usam o mesmo valor.
    private(set) var portraitAngleMain: CGFloat = 90
    private var portraitAngle: CGFloat = 90                 // cópia no sessionQueue
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var warnedLandscapeBuffer = false

    private func setupRotation(for camera: AVCaptureDevice?) {
        guard let camera else { return }
        guard let layer = previewLayer else {
            // Visor ainda não montado: tenta de novo em seguida.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.setupRotation(for: camera) }
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: layer)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                  options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async { self?.applyPortraitAngle(angle, camera: camera) }
        }
    }

    private func applyPortraitAngle(_ angle: CGFloat, camera: AVCaptureDevice) {
        portraitAngleMain = angle
        applyPreviewRotation()
        let previewAngle = Int(previewLayer?.connection?.videoRotationAngle ?? -1)
        sessionQueue.async {
            self.portraitAngle = angle
            if let problem = ObjCCatch.run(self.applyOutputOrientation) { log("Aviso (orientação): \(problem)") }
            let conn = self.videoOutput.connection(with: .video)
            log("Rotação \(camera.localizedName): \(Int(angle))° • quadros \(Int(conn?.videoRotationAngle ?? -1))° • preview \(previewAngle)°")
        }
    }

    /// Aplica o ângulo "em pé" no preview (chamado também quando a conexão do preview muda).
    func applyPreviewRotation() {
        guard let connection = previewLayer?.connection else { return }
        let angle = portraitAngleMain
        if connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
    }


    private let renderer = FrameRenderer()
    private var ciContext: CIContext { renderer.context }

    // Compartilhado entre filas (protegido por lock)
    private let lock = NSLock()
    private var panValue: CGFloat = 0.5
    private var wantZebra = false
    private var wantHistogram = false
    private var wantMini = false
    private var miniBusy = false
    private var lastMiniTime: CFTimeInterval = 0
    private var photoRequest: (mode: CaptureMode, orientation: HoldOrientation)?
    private var switchWork: (() -> Void)?          // roda no sessionQueue depois de congelar o quadro
    private var switchToken = 0

    // Gravação (somente no dataQueue)
    private var writerFrame: TrackWriter?
    private var writerBand: TrackWriter?
    private var plan: RecordingPlan?
    private var recordingActive = false
    private var writingStarted = false
    /// Áudio dos últimos segundos (dataQueue). A estabilização entrega o vídeo com atraso
    /// (Cinemática+ chega a ~2 s); sem guardar o áudio desse intervalo, o começo do vídeo ficava mudo.
    private var audioBacklog: [CMSampleBuffer] = []
    /// Áudio esperando a trilha aceitar mais dados (mantém a ordem).
    private var audioPending: [CMSampleBuffer] = []
    private var startTime: CMTime = .invalid
    // A estabilização entrega os quadros atrasados (~2 s na Cinemática+). Tudo o que o usuário
    // faz olhando o visor ao vivo (gravar, parar, foto, arrastar a faixa) leva a hora do relógio
    // da câmera, e cada quadro usa o que valia no instante em que foi capturado.
    private var requestedStart: CMTime = .invalid      // dataQueue
    private var requestedStop: CMTime = .invalid       // dataQueue
    private var stopSettings: (CaptureSettings, Date)?  // dataQueue
    private var panHistory: [(time: CMTime, pan: CGFloat)] = []   // protegido por `lock`
    private var photoRequestTime: CMTime = .invalid     // protegido por `lock`
    static func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    private var lastLoggedSecond = -1
    private var frameCounter = 0
    private var lastBufferSize = CGSize.zero
    private var lastAudioPublish = Date.distantPast
    private var awaitingFreshFrame = false
    /// Só contam como "imagem nova" quadros capturados depois da troca (com a estabilização,
    /// ainda chegam ~2 s de quadros antigos da câmera anterior).
    private var freshFrameSince: CMTime = .invalid
    private var framesAfterSwitch = 0

    /// Último quadro gravado: o som não passa dele (dataQueue).
    private var lastVideoTime: CMTime = .invalid
    /// Por que o sistema encerrou a gravação (main); entra no aviso de "salvo".
    private var systemStopReason: String?
    /// Tempo extra que o iOS dá para salvar se a pessoa sair do app (main).
    private var saveTask: UIBackgroundTaskIdentifier = .invalid
    private var pendingSaves = 0
    private var lastSpaceCheck = Date.distantPast      // main

    private var uiTimer: Timer?
    private var recordStartDate: Date?

    // MARK: Início

    @MainActor
    func start(settings: CaptureSettings) async {
        uiSettings = settings
        pan = CGFloat(settings.lastPan)
        setAnalysis(zebra: settings.zebra, histogram: settings.histogram)
        setMini(settings)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        log("FlowTake \(version) • \(UIDevice.current.model) • iOS \(UIDevice.current.systemVersion)")
        guard !isStarted else { return }
        let videoOK = await AVCaptureDevice.requestAccess(for: .video)
        let audioOK = await AVCaptureDevice.requestAccess(for: .audio)
        log("Permissões: câmera=\(videoOK) microfone=\(audioOK)")
        cameraDenied = !videoOK
        micDenied = !audioOK
        guard videoOK else { return }
        if !audioOK {
            log("Sem permissão de microfone: gravando sem som")
            flash("Sem microfone: os vídeos saem sem som")
        }
        observeSystemEvents()
        updateThermal()
        recoverInterruptedTakes()
        isStarted = true
        var cfg = settings
        if !audioOK { cfg.microphone = false }
        sessionQueue.async {
            self.config = cfg
            self.setupOutputsOnce()
            self.reconfigure()
            if !self.session.isRunning { self.session.startRunning() }
            log("Sessão rodando: \(self.session.isRunning)")
        }
        refreshThumbnail()
    }

    /// Recebe os ajustes quando o usuário muda algo na tela de Ajustes.
    func apply(_ new: CaptureSettings) {
        let old = uiSettings
        uiSettings = new
        setAnalysis(zebra: new.zebra, histogram: new.histogram)
        setMini(new)
        guard isStarted else { return }
        if old.manualLens != new.manualLens {
            // Básico ↔ Pro troca a câmera usada: transição com o quadro congelado.
            zoomLabel = "1"
            zoomMultiplier = 1
            beginSwitch {
                self.config = new
                self.currentStopLabel = "1"
                self.device = nil
                self.reconfigure()
            }
            return
        }
        let needsReconfig = old.sensor != new.sensor || old.fps != new.fps
            || old.stabilization != new.stabilization || old.microphone != new.microphone
        sessionQueue.async {
            self.config = new
            if needsReconfig { self.reconfigure() }
        }
    }

    private var miniSetting = false
    private var miniPaused = false

    private func setMini(_ s: CaptureSettings) {
        // Miniatura desligada nas câmeras do mesmo lado (a estabilização a atrasa).
        // Volta no modo frente + trás.
        miniSetting = false
        updateMini()
    }

    /// Pausa a miniatura enquanto uma tela (Ajustes) cobre o visor.
    func setMiniPaused(_ paused: Bool) {
        miniPaused = paused
        updateMini()
    }

    private func updateMini() {
        let on = miniSetting && !miniPaused
        lock.lock(); wantMini = on; lock.unlock()
        if !miniSetting && !isRecording { mini.image = nil }
    }

    private func setAnalysis(zebra: Bool, histogram: Bool) {
        lock.lock(); wantZebra = zebra; wantHistogram = histogram; lock.unlock()
        if !zebra { zebraImage = nil }
        if !histogram { self.histogram = [] }
    }

    // MARK: Configuração da sessão (sessionQueue)

    private var outputsReady = false

    private func setupOutputsOnce() {
        guard !outputsReady else { return }
        outputsReady = true
        session.beginConfiguration()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) } else { log("ERRO: saída de vídeo") }
        liveOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        liveOutput.alwaysDiscardsLateVideoFrames = true
        // Quadros pequenos (tamanho do visor): bastam para achar o rosto.
        if let problem = ObjCCatch.run({
            self.liveOutput.automaticallyConfiguresOutputBufferDimensions = false
            self.liveOutput.deliversPreviewSizedOutputBuffers = true
        }) { log("Aviso (guia ao vivo, tamanho): \(problem)") }
        liveOutput.setSampleBufferDelegate(self, queue: liveQueue)
        if session.canAddOutput(liveOutput) { session.addOutput(liveOutput) } else { log("Guia ao vivo: segunda saída não aceita") }
        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        session.commitConfiguration()
    }

    private func findCamera(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType]
        if position == .front {
            types = [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        } else if config.manualLens {
            // Lente física: libera ISO, obturador e foco manual (a câmera "combinada" não deixa).
            types = currentStopLabel == ".5"
                ? [.builtInUltraWideCamera, .builtInWideAngleCamera]
                : [.builtInWideAngleCamera]
        } else {
            types = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position).devices
        for type in types {
            if let d = found.first(where: { $0.deviceType == type }) { return d }
        }
        return found.first
    }

    /// (Re)monta câmera, microfone, formato e estabilização conforme `config` e a câmera escolhida.
    private func reconfigure() {
        let wantedPosition: AVCaptureDevice.Position = currentPositionOnSessionQueue
        session.beginConfiguration()

        // Câmera
        if device == nil || device?.position != wantedPosition {
            device = nil
            if let old = videoInput { session.removeInput(old); videoInput = nil }
            let t0 = CFAbsoluteTimeGetCurrent()
            if let camera = findCamera(wantedPosition),
               let input = try? AVCaptureDeviceInput(device: camera),
               session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
                device = camera
                log("Câmera: \(camera.localizedName) (\(wantedPosition == .back ? "traseira" : "frontal"))")
                if loggedFormats.insert(camera.uniqueID).inserted { logFormats(of: camera) }
                log("Troca: câmera aberta em \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms")
            } else {
                log("ERRO: não consegui abrir a câmera \(wantedPosition == .back ? "traseira" : "frontal")")
            }
        }

        // Microfone
        if config.microphone, audioInput == nil {
            if let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            } else {
                log("Aviso: microfone indisponível")
            }
        } else if !config.microphone, let input = audioInput {
            session.removeInput(input)
            audioInput = nil
            log("Microfone desligado nos ajustes")
        }

        for (name, step) in [("formato", self.applyFormat), ("estabilização", self.applyStabilization),
                             ("orientação", self.applyOutputOrientation), ("guia ao vivo", self.applyLiveGuide)] as [(String, () -> Void)] {
            if let problem = ObjCCatch.run(step) { log("Aviso (\(name)): \(problem)") }
        }
        session.commitConfiguration()
        // O iOS decide o modo depois do commit: confere o que ficou ativo de verdade.
        sessionQueue.asyncAfter(deadline: .now() + 1) { self.logActiveStabilization() }
        if switchStart > 0 {
            log("Troca: sessão pronta em \(switchElapsed()) ms")
            // O visor (camada de prévia) mostra a câmera nova logo depois daqui, mas os quadros
            // da gravação chegam ~2 s atrasados com a estabilização Cinemática/Cinemática+.
            // Esperar esses quadros deixava o desfoque na tela por 2,5 s; libera pelo tempo.
            DispatchQueue.main.async {
                let token = self.switchToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if self.switchToken == token { self.endSwitch() }
                }
            }
        }
        if let problem = ObjCCatch.run(self.refreshCaps) { log("Aviso (controles): \(problem)") }
        let committedAt = Self.hostNow()
        dataQueue.async {
            self.awaitingFreshFrame = true
            self.freshFrameSince = committedAt
            self.framesAfterSwitch = 0
        }
        let camera = device
        DispatchQueue.main.async {
            self.configVersion += 1
            self.setupRotation(for: camera)
        }
    }

    private var positionStorage: AVCaptureDevice.Position = .back
    private var currentPositionOnSessionQueue: AVCaptureDevice.Position { positionStorage }

    private func applyFormat() {
        guard let camera = device else { return }
        let fps = config.fps
        let candidates = camera.formats.filter { format in
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let fpsOK = format.videoSupportedFrameRateRanges.contains {
                $0.maxFrameRate >= Double(fps) && $0.minFrameRate <= Double(fps)
            }
            return subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange && fpsOK
        }
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        let wantedMode = config.stabilization.avMode
        let facts = candidates.map { f in
            FormatFacts(width: Int(dims(f).width), height: Int(dims(f).height),
                        stabilizes: wantedMode == .off || f.isVideoStabilizationModeSupported(wantedMode),
                        binned: f.isVideoBinned,
                        nativeZoom: !f.secondaryNativeResolutionZoomFactors.isEmpty)
        }
        var index = config.sensor == .uhd16x9 ? FormatPicker.best16x9(facts) : FormatPicker.best4x3(facts)
        if index == nil {
            index = FormatPicker.largest(facts)
            log("Aviso: formato \(config.sensor.rawValue) a \(fps)fps não existe nesta câmera — usando o maior disponível")
        }
        guard let index else {
            log("ERRO: nenhum formato a \(fps)fps")
            return
        }
        let format = candidates[index]
        let same = facts.indices.filter { facts[$0].width == facts[index].width && facts[$0].height == facts[index].height }
        log("Escolha do formato: \((same.firstIndex(of: index) ?? 0) + 1)º de \(same.count) com \(facts[index].width)x\(facts[index].height) • estabiliza \(facts[index].stabilizes ? "sim" : "não") • sensor \(facts[index].binned ? "agrupado" : "completo") • 2× nativo \(facts[index].nativeZoom ? "sim" : "não")")

        do {
            try camera.lockForConfiguration()
            camera.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
            if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                camera.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            // Zoom inicial: 1x (na câmera virtual, a lente principal)
            let switchOvers = camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
            zoomBase = switchOvers.first ?? 1
            let startZoom: CGFloat = (config.manualLens && currentStopLabel == "2") ? 2 : zoomBase
            camera.videoZoomFactor = min(max(startZoom, camera.minAvailableVideoZoomFactor), camera.maxAvailableVideoZoomFactor)
            camera.unlockForConfiguration()
        } catch {
            log("ERRO ao configurar formato: \(error.localizedDescription)")
            return
        }

        let d = dims(format)
        // O quadro chega em pé: largura e altura trocadas em relação ao sensor.
        let size = CGSize(width: CGFloat(min(d.width, d.height)), height: CGFloat(max(d.width, d.height)))
        let layout = CropLayout(bufferSize: size)
        log("Formato: \(d.width)x\(d.height) @\(fps)fps • quadro \(layout.frameSourceText) • faixa \(layout.bandSourceText)")
        let label = currentStopLabel
        DispatchQueue.main.async {
            self.bufferSize = size
            self.zoomLabel = label
        }
    }

    private func applyStabilization() {
        guard let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported else {
            log("Estabilização: não suportada")
            return
        }
        var mode = config.stabilization.avMode
        if let format = device?.activeFormat, !format.isVideoStabilizationModeSupported(mode) {
            let fallbacks: [AVCaptureVideoStabilizationMode] = mode == .cinematicExtended ? [.cinematic, .standard] : [.standard]
            let chosen = fallbacks.first { format.isVideoStabilizationModeSupported($0) } ?? .off
            log("Estabilização \(config.stabilization.rawValue) não suportada neste formato — usando \(chosen.rawValue)")
            mode = chosen
        }
        connection.preferredVideoStabilizationMode = mode
        log("Estabilização pedida: \(CameraReport.name(mode))")
    }

    /// Registra a estabilização que o iPhone ativou (pode ser diferente da pedida). sessionQueue.
    private func logActiveStabilization() {
        guard let connection = videoOutput.connection(with: .video) else { return }
        log("Estabilização ativa: \(CameraReport.name(connection.activeVideoStabilizationMode)) • pedida: \(CameraReport.name(connection.preferredVideoStabilizationMode))")
    }

    /// Liga a guia ao vivo só quando a estabilização atrasa os quadros do vídeo.
    /// Se não der para usar, a guia volta a sair dos quadros do vídeo (como em Padrão).
    private func applyLiveGuide() {
        var on = false
        if let connection = liveOutput.connection(with: .video) {
            let mode = videoOutput.connection(with: .video)?.preferredVideoStabilizationMode ?? .off
            on = mode == .cinematic || mode == .cinematicExtended
            if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
        }
        lock.lock()
        if on, !liveGuide { livePan = panValue }
        liveGuide = on
        lock.unlock()
        updateLiveConnection()
        liveFramer.reset()
        log("Guia ao vivo: \(on ? "ligada" : "desligada")")
    }

    /// Quadros sempre em pé e sem espelho; a rotação final de cada arquivo vai nos metadados.
    private func applyOutputOrientation() {
        orient(liveOutput.connection(with: .video))
        orient(videoOutput.connection(with: .video))
    }

    private func orient(_ connection: AVCaptureConnection?) {
        guard let connection else { return }
        let angle = portraitAngle
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        } else {
            log("Aviso: a câmera não aceita girar \(Int(angle))°; o app gira a imagem sozinho")
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    private func logFormats(of camera: AVCaptureDevice) {
        let lines = CameraReport.lines(of: camera)
        log("\(camera.localizedName) — \(lines.count) formatos de gravação:\n  " + lines.joined(separator: "\n  "))
    }

    // MARK: Capacidades e valores atuais

    private func refreshCaps() {
        guard let camera = device else { return }
        var c = CameraCaps()
        c.evRange = camera.minExposureTargetBias...camera.maxExposureTargetBias
        if camera.isExposureModeSupported(.custom) {
            let f = camera.activeFormat
            c.isoRange = f.minISO...f.maxISO
            let frame = 1.0 / Double(config.fps)
            let minS = CMTimeGetSeconds(f.minExposureDuration)
            let maxS = min(CMTimeGetSeconds(f.maxExposureDuration), frame)
            if maxS > minS { c.shutterRange = minS...maxS }
        }
        c.supportsWB = camera.isWhiteBalanceModeSupported(.locked)
        c.supportsLens = camera.isLockingFocusWithCustomLensPositionSupported
        c.supportsLock = camera.isExposureModeSupported(.locked) || camera.isFocusModeSupported(.locked)
        c.hasTorch = camera.hasTorch && camera.isTorchModeSupported(.on)

        // Zoom: na câmera virtual, fator 1 = ultra-angular (.5x) e o primeiro "switch over" = lente principal (1x).
        // Na frontal não há lentes para escolher: sem botões de zoom.
        var stops: [ZoomStop] = []
        if camera.position == .back {
            if config.manualLens {
                if AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil {
                    stops.append(ZoomStop(label: ".5", factor: 1, multiplier: 0.5))
                }
                stops.append(ZoomStop(label: "1", factor: 1, multiplier: 1))
                stops.append(ZoomStop(label: "2", factor: 2, multiplier: 2))
            } else {
                let base = zoomBase
                let maxZ = camera.maxAvailableVideoZoomFactor
                let minZ = camera.minAvailableVideoZoomFactor
                let wanted: [(String, CGFloat)] = [(".5", 0.5), ("1", 1), ("2", 2)]
                for (label, mult) in wanted {
                    let factor = base * mult
                    if factor >= minZ - 0.01 && factor <= maxZ + 0.01 {
                        stops.append(ZoomStop(label: label, factor: factor, multiplier: mult))
                    }
                }
            }
        }
        c.zoomStops = stops

        var m = ManualState()
        m.ev = camera.exposureTargetBias
        m.iso = camera.iso
        m.shutter = CMTimeGetSeconds(camera.exposureDuration)
        m.kelvin = Self.currentKelvin(of: camera) ?? 5600
        m.lens = camera.lensPosition
        let caps = c
        let values = m
        DispatchQueue.main.async {
            self.caps = caps
            self.manual = values
            self.torchOn = false
        }
        log("Controles: ISO \(c.isoRange.map { "\(Int($0.lowerBound))–\(Int($0.upperBound))" } ?? "não") • WB \(c.supportsWB) • foco manual \(c.supportsLens) • lanterna \(c.hasTorch) • zoom \(stops.map(\.label).joined(separator: "/"))")
    }

    // MARK: Ações da câmera

    func toggleCamera() {
        guard !isRecording, !isBusy, !isSwitching else { return }
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        beginSwitch {
            self.currentStopLabel = "1"
            self.positionStorage = next
            self.reconfigure()
        }
        position = next
        torchOn = false
        zoomLabel = "1"
        zoomMultiplier = 1
        lock.lock(); positionShared = next; lock.unlock()
    }

    func setZoom(_ stop: ZoomStop) {
        let previous = zoomLabel
        zoomMultiplier = stop.multiplier
        // Modo Pro: .5 é outra lente física — troca com transição.
        if uiSettings.manualLens && (stop.label == ".5") != (previous == ".5") {
            guard !isSwitching, !isRecording, !isBusy else { return }
            zoomLabel = stop.label
            beginSwitch {
                self.currentStopLabel = stop.label
                self.device = nil
                self.reconfigure()
            }
            return
        }
        zoomLabel = stop.label
        // Gravando: transição suave na velocidade escolhida (Ajustes > Transição de zoom).
        let duration = isRecording ? uiSettings.zoomTransition.duration : 0
        sessionQueue.async {
            if self.config.manualLens { self.currentStopLabel = stop.label }
            if duration > 0 {
                self.animateZoom(to: stop.factor, duration: duration)
                return
            }
            self.stopZoomAnimation()
            self.withDevice { camera in
                camera.ramp(toVideoZoomFactor: Self.clampZoom(stop.factor, camera), withRate: 8)
            }
        }
    }

    // MARK: Zoom com pinça

    /// Até 10× como no app Câmera (digital acima de 2×). No modo Pro a pinça fica na lente atual:
    /// para trocar entre .5 e 1 use os botões.
    static let maxMultiplier: CGFloat = 10

    func pinchZoom(to wanted: CGFloat) {
        guard !isSwitching, position == .back, !caps.zoomStops.isEmpty else { return }
        let pro = uiSettings.manualLens
        let onUltra = pro && zoomLabel == ".5"
        let minM: CGFloat = pro ? (onUltra ? 0.5 : 1) : (caps.zoomStops.first?.multiplier ?? 1)
        let maxM: CGFloat = onUltra ? 0.99 : Self.maxMultiplier
        let m = min(max(wanted, minM), maxM)
        zoomMultiplier = m
        if let stop = caps.zoomStops.last(where: { $0.multiplier <= m + 0.01 }) { zoomLabel = stop.label }
        // Gravando: a câmera persegue o dedo com amortecimento, sem passar o tremor para o vídeo.
        let lag = isRecording ? uiSettings.zoomTransition.pinchLag : 0
        sessionQueue.async {
            // Câmera virtual: fator = base × m. Lente física: principal = m; ultra-angular = m × 2.
            let factor: CGFloat = !pro ? self.zoomBase * m : (onUltra ? m * 2 : m)
            if lag > 0 {
                self.followZoom(to: factor, lag: lag)
                return
            }
            self.stopZoomAnimation()
            self.withDevice { camera in
                camera.videoZoomFactor = Self.clampZoom(factor, camera)
            }
        }
    }

    // MARK: Zoom suave (só no sessionQueue)
    // O iOS só oferece rampa de velocidade constante. Aqui o fator é aplicado a cada ~16 ms:
    // botões = curva que acelera e freia (ease-in-out); pinça = segue o alvo com atraso exponencial.
    // As contas são em escala logarítmica, para 1→2× e 2→4× parecerem iguais.

    private enum ZoomMotion {
        case ease(from: CGFloat, to: CGFloat, start: CFAbsoluteTime, duration: Double)
        case follow(to: CGFloat, lag: Double)
    }
    private var zoomMotion: ZoomMotion?
    private var zoomTimer: DispatchSourceTimer?
    private weak var zoomDevice: AVCaptureDevice?
    private var zoomLastTick: CFAbsoluteTime = 0

    private static func clampZoom(_ z: CGFloat, _ camera: AVCaptureDevice) -> CGFloat {
        min(max(z, camera.minAvailableVideoZoomFactor), camera.maxAvailableVideoZoomFactor)
    }

    private func animateZoom(to target: CGFloat, duration: Double) {
        guard let camera = device else { return }
        let to = Self.clampZoom(target, camera)
        let from = camera.videoZoomFactor
        guard from > 0, abs(log(to / from)) > 0.001 else { stopZoomAnimation(); return }
        zoomMotion = .ease(from: from, to: to, start: CFAbsoluteTimeGetCurrent(), duration: duration)
        startZoomTimer(camera)
    }

    private func followZoom(to target: CGFloat, lag: Double) {
        guard let camera = device else { return }
        zoomMotion = .follow(to: Self.clampZoom(target, camera), lag: lag)
        startZoomTimer(camera)
    }

    private func startZoomTimer(_ camera: AVCaptureDevice) {
        if zoomDevice !== camera || zoomTimer == nil { zoomLastTick = CFAbsoluteTimeGetCurrent() }
        zoomDevice = camera
        guard zoomTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.zoomTick() }
        zoomTimer = timer
        timer.resume()
    }

    private func stopZoomAnimation() {
        zoomTimer?.cancel()
        zoomTimer = nil
        zoomMotion = nil
        zoomDevice = nil
    }

    private func zoomTick() {
        // Câmera trocada no meio (lente, frontal, modo): para a animação.
        guard let motion = zoomMotion, let camera = device, camera === zoomDevice else {
            stopZoomAnimation(); return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let dt = max(now - zoomLastTick, 0)
        zoomLastTick = now
        let current = camera.videoZoomFactor
        guard current > 0 else { stopZoomAnimation(); return }
        var next: CGFloat
        var done = false
        switch motion {
        case let .ease(from, to, start, duration):
            let p = min(max((now - start) / duration, 0), 1)
            let e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2   // cúbica: acelera e freia
            next = from * pow(to / from, CGFloat(e))
            done = p >= 1
        case let .follow(to, lag):
            let k = 1 - exp(-dt / lag)
            next = current * pow(to / current, CGFloat(k))
            if abs(log(to / next)) < 0.002 { next = to; done = true }
        }
        if abs(next - current) > 0.0001 {
            withDevice { $0.videoZoomFactor = Self.clampZoom(next, $0) }
        }
        if done { stopZoomAnimation() }
    }

    // MARK: Transição de troca

    /// Congela o quadro atual (o visor mostra desfocado), depois roda `work` no sessionQueue.
    /// Quando a câmera nova manda imagem, o quadro congelado some num fade.
    func beginSwitch(_ work: @escaping () -> Void) {
        switchToken += 1
        let token = switchToken
        isSwitching = true
        switchStart = CFAbsoluteTimeGetCurrent()
        switchSnapshotMirrored = position == .front
        // Sobra de uma troca anterior não pode encerrar esta antes da hora.
        dataQueue.async { self.awaitingFreshFrame = false; self.framesAfterSwitch = 0 }
        lock.lock(); switchWork = work; lock.unlock()
        // Sem quadros chegando (ex.: sessão parada): segue mesmo assim.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.runPendingSwitchWork() }
        // Segurança: nunca fica preso no desfoque.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if self.switchToken == token { self.endSwitch() }
        }
    }

    private func runPendingSwitchWork() {
        lock.lock(); let work = switchWork; switchWork = nil; lock.unlock()
        if let work { sessionQueue.async(execute: work) }
    }

    private func endSwitch() {
        guard isSwitching else { return }
        isSwitching = false
        if switchStart > 0 { log("Troca: imagem nova em \(switchElapsed()) ms"); switchStart = 0 }
        let token = switchToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if self.switchToken == token && !self.isSwitching { self.switchSnapshot = nil }
        }
    }

    func toggleTorch() {
        let on = !torchOn
        torchOn = on
        sessionQueue.async {
            self.withDevice { camera in
                guard camera.hasTorch else { return }
                if on, camera.isTorchModeSupported(.on) {
                    try? camera.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
                } else {
                    camera.torchMode = .off
                }
            }
        }
    }

    /// Toque no visor (coordenadas 0...1 da tela) → foco e exposição naquele ponto.
    @MainActor
    func focus(atDisplayPoint p: CGPoint) {
        guard let layer = previewLayer, layer.bounds.width > 0 else { return }
        let layerPoint = CGPoint(x: p.x * layer.bounds.width, y: p.y * layer.bounds.height)
        let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        guard devicePoint.x.isFinite, devicePoint.y.isFinite else { return }
        manual.focusAuto = true
        manual.exposureAuto = true
        manual.aeafLocked = false
        focusGeneration += 1
        let generation = focusGeneration
        sessionQueue.async {
            self.lockedOnSession = false
            self.sessionFocusGen = generation
            self.withDevice { camera in
                if camera.isFocusPointOfInterestSupported, camera.isFocusModeSupported(.autoFocus) {
                    camera.focusPointOfInterest = devicePoint
                    camera.focusMode = .autoFocus
                }
                if camera.isExposurePointOfInterestSupported, camera.isExposureModeSupported(.autoExpose) {
                    camera.exposurePointOfInterest = devicePoint
                    camera.exposureMode = .autoExpose
                }
            }
        }
        // Depois de focar no ponto, volta ao contínuo — a não ser que, nesse meio tempo,
        // o AE/AF tenha sido travado ou outro toque tenha focado de novo.
        sessionQueue.asyncAfter(deadline: .now() + 1.2) {
            guard !self.lockedOnSession, generation == self.sessionFocusGen else { return }
            self.withDevice { camera in
                if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            }
        }
    }

    func setEV(_ value: Float) {
        manual.ev = value
        sessionQueue.async {
            self.withDevice { camera in
                let v = min(max(value, camera.minExposureTargetBias), camera.maxExposureTargetBias)
                camera.setExposureTargetBias(v, completionHandler: nil)
            }
        }
    }

    func setISO(_ value: Float) {
        manual.iso = value
        manual.exposureAuto = false
        applyCustomExposure()
    }

    func setShutter(_ seconds: Double) {
        manual.shutter = seconds
        manual.exposureAuto = false
        applyCustomExposure()
    }

    private func applyCustomExposure() {
        let iso = manual.iso, seconds = manual.shutter, fps = uiSettings.fps
        sessionQueue.async {
            self.withDevice { camera in
                guard camera.isExposureModeSupported(.custom) else { return }
                let f = camera.activeFormat
                let i = min(max(iso, f.minISO), f.maxISO)
                let maxS = min(CMTimeGetSeconds(f.maxExposureDuration), 1.0 / Double(fps))
                let s = min(max(seconds, CMTimeGetSeconds(f.minExposureDuration)), maxS)
                camera.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000),
                                             iso: i, completionHandler: nil)
            }
        }
    }

    func setExposureAuto() {
        manual.exposureAuto = true
        manual.ev = 0
        sessionQueue.async {
            self.withDevice { camera in
                if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
                camera.setExposureTargetBias(0, completionHandler: nil)
            }
        }
    }

    func setKelvin(_ kelvin: Float) {
        manual.kelvin = kelvin
        manual.wbAuto = false
        sessionQueue.async {
            self.withDevice { camera in
                guard camera.isWhiteBalanceModeSupported(.locked) else { return }
                let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
                let raw = camera.deviceWhiteBalanceGains(for: values)
                guard let g = Self.safeGains(raw, max: camera.maxWhiteBalanceGain) else {
                    log("WB \(Int(kelvin))K: ganhos inválidos (\(raw.redGain), \(raw.greenGain), \(raw.blueGain)) — ignorado")
                    return
                }
                camera.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            }
        }
    }

    func setWBAuto() {
        manual.wbAuto = true
        sessionQueue.async {
            self.withDevice { camera in
                if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    camera.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            }
        }
    }

    func setLens(_ position: Float) {
        manual.lens = position
        manual.focusAuto = false
        sessionQueue.async {
            self.withDevice { camera in
                guard camera.isLockingFocusWithCustomLensPositionSupported else { return }
                camera.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
            }
        }
    }

    func setFocusAuto() {
        manual.focusAuto = true
        sessionQueue.async {
            self.withDevice { camera in
                if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            }
        }
    }

    /// Toque longo no visor, como na Câmera do iPhone: foca e mede naquele ponto e trava.
    @MainActor
    func lockFocus(atDisplayPoint p: CGPoint) {
        focus(atDisplayPoint: p)
        manual.aeafLocked = true
        sessionQueue.async { self.lockedOnSession = true }
        // Trava só depois que o foco e a exposição terminarem de acertar no ponto
        // (travar no meio da busca deixava a imagem fosca). Limite de 2,5 s.
        let started = CFAbsoluteTimeGetCurrent()
        func tryLock() {
            guard self.lockedOnSession, let camera = self.device else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            let busy = camera.isAdjustingFocus || camera.isAdjustingExposure
            if elapsed < 0.3 || (busy && elapsed < 2.5) {
                self.sessionQueue.asyncAfter(deadline: .now() + 0.1) { tryLock() }
                return
            }
            self.withDevice { camera in
                if camera.isExposureModeSupported(.locked) { camera.exposureMode = .locked }
                if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
                log("AE/AF travado no ponto em \(Int(elapsed * 1000)) ms\(busy ? " (ainda ajustando)" : ""): lente \(String(format: "%.2f", camera.lensPosition)) • \(camera.localizedName) • foco mínimo \(camera.minimumFocusDistance) mm")
                // Lente no limite de perto: o objeto está mais perto do que esta lente foca.
                // A Câmera do iPhone troca sozinha para a ultra-angular (macro); no PRO a lente é fixa.
                if camera.lensPosition <= 0.02, self.config.manualLens, self.currentStopLabel != ".5" {
                    DispatchQueue.main.async {
                        self.macroHint = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.macroHint = false }
                    }
                }
            }
        }
        sessionQueue.async { tryLock() }
        flash("Bloqueio AE/AF")
    }

    func toggleAEAFLock() {
        let lockIt = !manual.aeafLocked
        manual.aeafLocked = lockIt
        sessionQueue.async {
            self.lockedOnSession = lockIt
            self.withDevice { camera in
                if lockIt {
                    if camera.isExposureModeSupported(.locked) { camera.exposureMode = .locked }
                    if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
                    log("AE/AF travado: exposição \(camera.exposureMode == .locked ? "travada" : "livre") • foco \(camera.focusMode == .locked ? "travado" : "livre")")
                } else {
                    if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
                    if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                }
            }
        }
        flash(lockIt ? "Exposição e foco travados" : "Exposição e foco automáticos")
    }

    /// Ajusta a câmera com segurança: se o iOS recusar (exceção), registra no log em vez de fechar o app.
    private func withDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let camera = device else { return }
        do {
            try camera.lockForConfiguration()
            if let problem = ObjCCatch.run({ body(camera) }) {
                log("Ajuste recusado pela câmera: \(problem)")
            }
            camera.unlockForConfiguration()
        } catch {
            log("ERRO ao ajustar a câmera: \(error.localizedDescription)")
        }
    }

    /// Ganhos de balanço de branco válidos (números finitos entre 1 e o máximo), ou nil.
    static func safeGains(_ g: AVCaptureDevice.WhiteBalanceGains, max maxGain: Float) -> AVCaptureDevice.WhiteBalanceGains? {
        guard g.redGain.isFinite, g.greenGain.isFinite, g.blueGain.isFinite, maxGain.isFinite, maxGain >= 1 else { return nil }
        var out = g
        out.redGain = Swift.min(Swift.max(g.redGain, 1), maxGain)
        out.greenGain = Swift.min(Swift.max(g.greenGain, 1), maxGain)
        out.blueGain = Swift.min(Swift.max(g.blueGain, 1), maxGain)
        return out
    }

    /// Temperatura atual (K) sem risco: o iOS lança exceção se os ganhos ainda não forem válidos.
    static func currentKelvin(of camera: AVCaptureDevice) -> Float? {
        let gains = camera.deviceWhiteBalanceGains
        guard let g = safeGains(gains, max: camera.maxWhiteBalanceGain),
              g.redGain == gains.redGain, g.greenGain == gains.greenGain, g.blueGain == gains.blueGain else { return nil }
        var temp: Float?
        let problem = ObjCCatch.run {
            temp = camera.temperatureAndTintValues(for: g).temperature
        }
        if let problem { log("Temperatura indisponível: \(problem)") }
        guard let t = temp, t.isFinite, t > 1000, t < 20000 else { return nil }
        return t
    }

    // MARK: Foto dupla

    func takePhoto(mode: CaptureMode, orientation: HoldOrientation) {
        // A foto é do instante do toque: espera chegar o quadro capturado nesse instante.
        lock.lock()
        snapshotStorage = uiSettings
        photoRequest = (mode, orientation)
        photoRequestTime = Self.hostNow()
        lock.unlock()
    }

    /// Guarda a posição da faixa com a hora (chamar com `lock` travado). Mantém ~6 s.
    private func recordPan(_ value: CGFloat, at time: CMTime) {
        panHistory.append((time, value))
        if let last = panHistory.last?.time {
            panHistory.removeAll { CMTimeGetSeconds(last - $0.time) > 6 }
        }
    }

    /// Posição da faixa que valia no instante `time` (chamar com `lock` travado).
    private func pan(at time: CMTime) -> CGFloat {
        guard time.isValid else { return panValue }
        var value: CGFloat?
        for entry in panHistory {
            if CMTimeCompare(entry.time, time) <= 0 { value = entry.pan } else { break }
        }
        return value ?? panHistory.first?.pan ?? panValue
    }

    private func capturePhoto(_ image: CIImage, layout: CropLayout, pan: CGFloat,
                              request: (mode: CaptureMode, orientation: HoldOrientation)) {
        let stamp = RecordingFiles.stamp()
        let settings = uiSettingsSnapshot()
        let front = positionSnapshot == .front
        let landscape = request.orientation.isLandscape
        let wantsVertical = request.mode != .horizontal
        let wantsHorizontal = request.mode != .vertical
        let angle = request.orientation.fileAngle(front: front)
        let mirror = front && settings.mirrorFront

        // quadro = 9:16 em pé / 16:9 deitado; faixa = o contrário
        var crops: [(String, String, CGRect)] = []
        let frameFormat = landscape ? "16:9" : "9:16"
        let bandFormat = landscape ? "9:16" : "16:9"
        let wantFrame = landscape ? wantsHorizontal : wantsVertical
        let wantBand = landscape ? wantsVertical : wantsHorizontal
        if wantFrame { crops.append((frameFormat, frameFormat == "9:16" ? "vertical_9x16" : "horizontal_16x9", layout.frameRect())) }
        if wantBand { crops.append((bandFormat, bandFormat == "9:16" ? "vertical_9x16" : "horizontal_16x9", layout.bandRect(pan: pan))) }

        let look = bakedLook()
        var images: [(String, String, CGImage)] = []
        for (format, suffix, r) in crops {
            let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
            var piece = image.cropped(to: ciRect)
            if mirror { piece = piece.oriented(.upMirrored) }
            piece = piece.oriented(CGImagePropertyOrientation(clockwise: angle))
            if let look { piece = look.apply(piece) }
            if let cg = ciContext.createCGImage(piece, from: piece.extent) {
                images.append((format, suffix, cg))
            }
        }
        DispatchQueue.main.async { self.haptic(.medium) }

        saveQueue.async {
            var items: [ReviewItem] = []
            for (format, suffix, cg) in images {
                guard let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.92) else { continue }
                let url = RecordingFiles.folder.appendingPathComponent("FlowTake_\(stamp)_\(suffix).jpg")
                do {
                    try data.write(to: url)
                    items.append(ReviewItem(url: url, isVideo: false, format: format))
                    log("Foto \(format): \(cg.width)x\(cg.height)")
                } catch {
                    log("ERRO ao salvar foto: \(error.localizedDescription)")
                }
            }
            self.finish(items: items, settings: settings, date: Date())
        }
    }

    /// Marca o momento atual da gravação.
    @MainActor
    func addMarker() {
        guard isRecording, let start = recordStartDate else { return }
        let t = Date().timeIntervalSince(start)
        if let last = markers.last, t - last < 1 { return }   // toque duplo sem querer
        markers.append(t)
        if let key = recordingKey { MarkerStore.save(markers, key: key) }
        haptic(.rigid)
        flash("Marca \(markers.count) · \(MarkerChips.text(t))")
    }

    @MainActor
    func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    private func uiSettingsSnapshot() -> CaptureSettings {
        lock.lock(); defer { lock.unlock() }
        return snapshotStorage
    }
    private var snapshotStorage = CaptureSettings()

    /// Câmera atual, lida de outras filas.
    private var positionSnapshot: AVCaptureDevice.Position {
        lock.lock(); defer { lock.unlock() }
        return positionShared
    }
    private var positionShared: AVCaptureDevice.Position = .back

    // MARK: Gravação

    @MainActor
    func startRecording(orientation: HoldOrientation) {
        guard !isRecording, !isBusy else { return }
        if let free = RecordingFiles.freeBytes, free < RecordingFiles.minimumFreeBytes {
            flash("Pouco espaço no iPhone: libere espaço para gravar")
            log("Gravação não iniciada: \(free / 1_000_000) MB livres")
            return
        }
        isBusy = true
        systemStopReason = nil
        let pressTime = Self.hostNow()
        let pressDate = Date()
        let s = uiSettings
        let front = position == .front
        lock.lock(); snapshotStorage = s; positionShared = position; lock.unlock()
        recordingOrientation = orientation
        let layout = CropLayout(bufferSize: bufferSize)
        let landscape = orientation.isLandscape
        let plan = RecordingPlan(
            frameIsVertical: !landscape,
            recordFrame: landscape ? s.mode.recordsHorizontal : s.mode.recordsVertical,
            recordBand: landscape ? s.mode.recordsVertical : s.mode.recordsHorizontal,
            angle: orientation.fileAngle(front: front),
            mirror: front && s.mirrorFront,
            look: bakedLook())
        haptic(.light)
        let stamp = RecordingFiles.stamp()
        markers = []
        recordingKey = "FlowTake_\(stamp)"
        // Já no começo: se o take for interrompido, a cor de cada arquivo continua certa.
        MarkerStore.saveBand(key: "FlowTake_\(stamp)", bandIsVertical: landscape)

        dataQueue.async {
            let folder = AppFolders.emGravacao
            let audioSettings: [String: Any]? = s.microphone
                ? self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: s.fileFormat.fileType) as? [String: Any]
                : nil
            let transform = CGAffineTransform(rotationAngle: plan.angle)
            func fileName(vertical: Bool) -> URL {
                folder.appendingPathComponent("FlowTake_\(stamp)_\(vertical ? "vertical_9x16" : "horizontal_16x9").mov")
            }
            do {
                let fr = layout.frameRect(), br = layout.bandRect(pan: 0.5)
                log("Qualidade: quadro \(Int(layout.bufferSize.width))×\(Int(layout.bufferSize.height)) • moldura real \(Int(fr.width))×\(Int(fr.height)) → \(Int(layout.storedFrameSize(s.resolution).width))×\(Int(layout.storedFrameSize(s.resolution).height)) • faixa real \(Int(br.width))×\(Int(br.height)) → \(Int(layout.storedBandSize(s.resolution).width))×\(Int(layout.storedBandSize(s.resolution).height)) • \(s.codec.rawValue) \(s.bitrate(for: layout.storedFrameSize(s.resolution)) / 1_000_000) Mbps (faixa \(s.bandBitrate(for: layout.storedBandSize(s.resolution)) / 1_000_000)) • \(s.quality.rawValue) • \(s.stabilization.rawValue)")
                if plan.recordFrame {
                    let size = layout.storedFrameSize(s.resolution)
                    self.writerFrame = try TrackWriter(
                        name: plan.frameIsVertical ? "9:16" : "16:9",
                        url: fileName(vertical: plan.frameIsVertical),
                        storedSize: size,
                        codec: s.codec, bitrate: s.bitrate(for: size), frameRate: s.fps,
                        transform: transform, audioSettings: audioSettings)
                }
                if plan.recordBand {
                    let size = layout.storedBandSize(s.resolution)
                    self.writerBand = try TrackWriter(
                        name: plan.frameIsVertical ? "16:9" : "9:16",
                        url: fileName(vertical: !plan.frameIsVertical),
                        storedSize: size,
                        codec: s.codec, bitrate: s.bandBitrate(for: size), frameRate: s.fps,
                        transform: transform, audioSettings: audioSettings)
                }
            } catch {
                log("ERRO ao preparar arquivos: \(error.localizedDescription)")
                self.writerFrame = nil
                self.writerBand = nil
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.flash("Erro ao iniciar (Ajustes › Reportar problema)")
                }
                return
            }
            self.plan = plan
            self.writingStarted = false
            self.audioPending = []
            self.startTime = .invalid
            self.requestedStart = pressTime
            self.requestedStop = .invalid
            self.stopSettings = nil
            self.lastLoggedSecond = -1
            self.recordingActive = true
            let sizes = [self.writerFrame, self.writerBand].compactMap { $0 }
                .map { "\($0.name) \(Int($0.storedSize.width))x\(Int($0.storedSize.height))" }
            log("Gravação: \(s.mode.rawValue) • celular \(orientation.name) • \(sizes.joined(separator: ", ")) • \(s.fps)fps • \(s.codec.rawValue) • áudio=\(audioSettings != nil)")

            DispatchQueue.main.async {
                self.isBusy = false
                self.isRecording = true
                self.elapsed = 0
                self.droppedFrames = 0
                // Mesmo instante do 1º quadro do arquivo: as marcas caem no ponto certo.
                self.recordStartDate = pressDate
                UIApplication.shared.isIdleTimerDisabled = true
                self.uiTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    guard let self, let start = self.recordStartDate else { return }
                    self.elapsed = Date().timeIntervalSince(start)
                    self.checkSpace()
                }
            }
        }
    }

    @MainActor
    func stopRecording(immediately: Bool = false) {
        guard isRecording, !isBusy else { return }
        isBusy = true
        uiTimer?.invalidate()
        uiTimer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        haptic(.light)
        beginSave()
        let settings = uiSettings
        let date = recordStartDate ?? Date()
        recordingKey = nil      // marcas e cor já foram salvas durante a gravação

        // A tela já mostra parado; o arquivo ainda recebe os quadros atrasados até o instante
        // do toque (a estabilização entrega ~2 s depois). Segurança: fecha em até 4 s.
        isRecording = false
        let stopTime = Self.hostNow()
        dataQueue.async {
            self.requestedStop = stopTime
            self.stopSettings = (settings, date)
            if immediately { self.finishWriting() }
        }
        dataQueue.asyncAfter(deadline: .now() + 4) {
            if self.recordingActive, self.requestedStop.isValid, CMTimeCompare(self.requestedStop, stopTime) == 0 {
                log("Fim da gravação pelo tempo limite (quadros não chegaram)")
                self.finishWriting()
            }
        }
    }

    /// Fecha os arquivos (dataQueue). Chamado quando chega o quadro do instante do "parar".
    private func finishWriting() {
        guard recordingActive else { return }
        let (settings, date) = stopSettings ?? (uiSettingsSnapshot(), Date())
        recordingActive = false
        requestedStop = .invalid
        requestedStart = .invalid
        stopSettings = nil
        // Áudio até o instante do "parar".
        if startTime.isValid {
            flushAudio()
        }
        if writingStarted, lastVideoTime.isValid {
            // Interrompido, o som pode ter passado da imagem (a estabilização atrasa os quadros):
            // os arquivos terminam junto com o último quadro, sem imagem parada no fim.
            let end = CMTimeAdd(lastVideoTime, CMTime(value: 1, timescale: CMTimeScale(max(settings.fps, 1))))
            for t in [writerFrame, writerBand].compactMap({ $0 }) where t.writer.status == .writing {
                t.writer.endSession(atSourceTime: end)
            }
        }
        // 9:16 primeiro na revisão
        var writers = [writerFrame, writerBand].compactMap { $0 }
        writers.sort { $0.name == "9:16" && $1.name != "9:16" }
        writerFrame = nil
        writerBand = nil
        plan = nil

        guard writingStarted else {
            writers.forEach { $0.writer.cancelWriting() }
            log("Gravação cancelada: nenhum quadro chegou")
            DispatchQueue.main.async {
                self.isBusy = false
                self.isRecording = false
                self.mini.image = nil
                self.flash("Nada foi gravado (Ajustes › Reportar problema)")
                self.endSave()
            }
            return
        }

        let reasons = dropReasons.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        log("Resumo do take: \(renderCount) quadros • câmera descartou \(captureDrops)\(reasons.isEmpty ? "" : " (\(reasons))") • preparo por quadro: média \(String(format: "%.1f", renderTotal / Double(max(renderCount, 1)) * 1000)) ms, pior \(String(format: "%.1f", renderWorst * 1000)) ms")

        let group = DispatchGroup()
        for t in writers {
            t.videoInput.markAsFinished()
            t.audioInput?.markAsFinished()
            group.enter()
            t.writer.finishWriting { group.leave() }
        }
        group.notify(queue: saveQueue) {
            let done = writers
            for t in done {
                if t.writer.status == .completed {
                    let bytes = (try? FileManager.default.attributesOfItem(atPath: t.url.path)[.size] as? Int) ?? 0
                    log("\(t.name): OK • \(t.appendedFrames) quadros • \(t.droppedFrames) perdidos • \(bytes / 1_000_000) MB • \(String(format: "%.1f", Double(bytes) * 8 * Double(settings.fps) / Double(max(t.appendedFrames, 1)) / 1_000_000)) Mbps reais")
                } else {
                    // Os blocos já gravados continuam valendo: tenta entregar mesmo assim.
                    log("\(t.name): FALHOU • \(t.writer.error?.localizedDescription ?? "sem detalhe")")
                }
            }
            DispatchQueue.main.async {
                self.isBusy = false
                self.isRecording = false
                self.mini.image = nil
            }
            Task {
                let t0 = CFAbsoluteTimeGetCurrent()
                var items: [ReviewItem] = []
                for t in done {
                    let broken = t.writer.status != .completed
                    if broken, !(await TakeFiles.isPlayable(t.url)) { continue }
                    if let url = await TakeFiles.deliver(t.url, to: RecordingFiles.folder,
                                                         as: settings.fileFormat.fileType, rewrite: broken) {
                        items.append(ReviewItem(url: url, isVideo: true, format: t.name))
                    }
                }
                log("Arquivos prontos em \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms")
                self.finish(items: items, settings: settings, date: date)
            }
        }
    }

    // MARK: Não perder o take

    /// Encerra e salva a gravação por conta própria (ligação, outro app, espaço, calor).
    private func stopForSystem(_ reason: String) {
        DispatchQueue.main.async {
            guard self.isRecording else { return }
            log("Encerrando a gravação: \(reason)")
            self.systemStopReason = reason
            self.stopRecording(immediately: true)
        }
    }

    /// A cada 5 s de gravação (main).
    private func checkSpace() {
        guard Date().timeIntervalSince(lastSpaceCheck) > 5 else { return }
        lastSpaceCheck = Date()
        DispatchQueue.global(qos: .utility).async {
            guard let free = RecordingFiles.freeBytes, free < RecordingFiles.minimumFreeBytes else { return }
            self.stopForSystem("Espaço acabando")
        }
    }

    /// Pede ao iOS tempo para terminar de salvar mesmo se a pessoa sair do app (main).
    @MainActor
    private func beginSave() {
        pendingSaves += 1
        guard saveTask == .invalid else { return }
        saveTask = UIApplication.shared.beginBackgroundTask(withName: "Salvar gravação") { [weak self] in
            // Acabou o tempo: o que faltar é recuperado quando o app abrir de novo.
            MainActor.assumeIsolated { self?.releaseSaveTask() }
        }
    }

    @MainActor
    private func endSave() {
        pendingSaves = max(pendingSaves - 1, 0)
        if pendingSaves == 0 { releaseSaveTask() }
    }

    @MainActor
    private func releaseSaveTask() {
        guard saveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(saveTask)
        saveTask = .invalid
    }

    /// Takes que ficaram na pasta interna: o app fechou antes de terminar. Chamado uma vez, ao abrir.
    @MainActor
    private func recoverInterruptedTakes() {
        // A lista é feita antes de poder gravar: nunca pega um take em andamento.
        let files = ((try? FileManager.default.contentsOfDirectory(at: AppFolders.emGravacao,
                                                                   includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "mov" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { return }
        let type = uiSettings.fileFormat.fileType
        let takes = Dictionary(grouping: files) { MarkerStore.key(forFilename: $0.lastPathComponent) }
        log("Takes interrompidos encontrados: \(takes.count)")
        Task {
            for key in takes.keys.sorted() {
                await self.recover(key: key, files: takes[key] ?? [], type: type)
            }
        }
    }

    private func recover(key: String, files: [URL], type: AVFileType) async {
        // Se a recuperação fechar o app, na próxima vez o arquivo vai como está (sem ficar em círculo).
        let triedKey = "flowtake.recuperando"
        let triedBefore = UserDefaults.standard.string(forKey: triedKey) == key
        UserDefaults.standard.set(key, forKey: triedKey)
        var items: [ReviewItem] = []
        for raw in files {
            let vertical = raw.lastPathComponent.contains("vertical")
            let playable = triedBefore ? false : await TakeFiles.isPlayable(raw)
            if playable, let url = await TakeFiles.deliver(raw, to: RecordingFiles.folder, as: type, rewrite: true) {
                items.append(ReviewItem(url: url, isVideo: true, format: vertical ? "9:16" : "16:9"))
                log("Recuperado: \(url.lastPathComponent)")
            } else if TakeFiles.move(raw, to: RecordingFiles.folder) != nil {
                log("Não abriu; deixado em Arquivos › FlowTake › Gravações: \(raw.lastPathComponent)")
            }
        }
        UserDefaults.standard.removeObject(forKey: triedKey)
        items.sort { $0.format == "9:16" && $1.format != "9:16" }
        var saved = false
        if !items.isEmpty, PhotoLibrary.canRead {
            do {
                try await PhotoLibrary.save(items, date: RecordingFiles.date(fromName: key) ?? Date())
                saved = true
                Self.removeFiles(items.map(\.url))
            } catch {
                log("ERRO ao salvar o take recuperado: \(error.localizedDescription)")
            }
        }
        let wasSaved = saved
        let message = items.isEmpty ? "Um take interrompido não abriu (Arquivos › FlowTake › Gravações)"
            : saved ? "Take interrompido recuperado ✓"
            : "Take interrompido recuperado (Arquivos › FlowTake › Gravações)"
        await MainActor.run {
            self.flash(message)
            if wasSaved { self.refreshThumbnail() }
        }
    }

    /// Salva no álbum FlowTake do app Fotos e mostra a revisão (se ligada nos Ajustes).
    /// Sem acesso ao Fotos, os arquivos ficam no app (Arquivos › FlowTake).
    private func finish(items: [ReviewItem], settings: CaptureSettings, date: Date) {
        guard !items.isEmpty else {
            DispatchQueue.main.async {
                self.flash("Falha ao gravar (Ajustes › Reportar problema)")
                self.endSave()
            }
            return
        }
        let n = items.count
        let isVideo = items.first?.isVideo == true
        let what = isVideo ? (n > 1 ? "\(n) vídeos" : "Vídeo") : (n > 1 ? "\(n) fotos" : "Foto")
        // Concordância: "Vídeo salvo", "2 vídeos salvos", "Foto salva", "2 fotos salvas".
        let savedWord = isVideo ? (n > 1 ? "salvos" : "salvo") : (n > 1 ? "salvas" : "salva")
        let keptWord = isVideo ? (n > 1 ? "guardados" : "guardado") : (n > 1 ? "guardadas" : "guardada")
        let thumb = Thumbnails.make(for: items[0].url, maxSide: 160)

        Task {
            var saved = false
            if await PhotoLibrary.requestAccess() {
                do {
                    try await PhotoLibrary.save(items, date: date)
                    saved = true
                    log("Salvo no álbum FlowTake: \(items.map { $0.url.lastPathComponent }.joined(separator: ", "))")
                } catch {
                    log("ERRO ao salvar no Fotos: \(error.localizedDescription)")
                }
            } else {
                log("Sem acesso ao Fotos: arquivos ficam no app")
            }
            let result = saved ? "\(what) \(savedWord) no álbum FlowTake" : "\(what) \(keptWord) no app (Arquivos › No meu iPhone › FlowTake › Gravações)"
            let askReview = items.first?.isVideo == true && ReviewPrompt.recordSuccess()
            await MainActor.run {
                if let thumb { self.lastThumbnail = thumb }
                if askReview { self.wantsReview = true }
                let reason = isVideo ? self.systemStopReason : nil
                if isVideo { self.systemStopReason = nil }
                let message = reason.map { "\($0). \(result)" } ?? result
                // Foto tirada gravando: só o aviso rápido (a revisão cobriria a câmera e o
                // botão de volume deixaria de parar a gravação). Os 3 primeiros takes mostram a revisão.
                let firstTakes = isVideo && Self.reviewsShown < 3
                if (settings.showReview || firstTakes) && !self.isRecording {
                    if firstTakes { Self.reviewsShown += 1 }
                    self.review = ReviewData(items: items, savedToPhotos: saved, message: message)
                    if saved { self.pendingCleanup = items.map(\.url) }
                } else {
                    self.flash(saved && reason == nil ? "\(what) \(savedWord) ✓" : message)
                    if saved { Self.removeFiles(items.map(\.url)) }
                }
                if isVideo { self.endSave() }
            }
        }
    }

    /// Quantas revisões já apareceram sozinhas (as 3 primeiras mostram os dois vídeos lado a lado).
    private static var reviewsShown: Int {
        get { UserDefaults.standard.integer(forKey: "flowtake.reviewsShown") }
        set { UserDefaults.standard.set(newValue, forKey: "flowtake.reviewsShown") }
    }

    /// Arquivos que a revisão ainda está usando (apagados quando ela fecha).
    private var pendingCleanup: [URL] = []

    @MainActor
    func reviewClosed() {
        Self.removeFiles(pendingCleanup)
        pendingCleanup = []
    }

    private static func removeFiles(_ urls: [URL]) {
        DispatchQueue.global(qos: .utility).async {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Miniatura do botão da galeria: o item mais novo do álbum DualCam.
    func refreshThumbnail() {
        Task {
            guard PhotoLibrary.canRead else { return }
            let latest = await Task.detached(priority: .utility) { PhotoLibrary.fetchAssets().first }.value
            guard let latest else {
                await MainActor.run { self.lastThumbnail = nil }
                return
            }
            let image = await PhotoLibrary.thumbnail(for: latest, side: 60)
            await MainActor.run { self.lastThumbnail = image }
        }
    }

    /// Minutos que ainda cabem no armazenamento com os ajustes atuais.
    func remainingMinutes(settings: CaptureSettings) -> Int? {
        guard let free = RecordingFiles.freeBytes else { return nil }
        let layout = CropLayout(bufferSize: bufferSize)
        var bitsPerSecond = 0
        if settings.mode.recordsVertical { bitsPerSecond += settings.bitrate(for: layout.storedFrameSize(settings.resolution)) }
        if settings.mode.recordsHorizontal { bitsPerSecond += settings.bandBitrate(for: layout.storedBandSize(settings.resolution)) }
        guard bitsPerSecond > 0 else { return nil }
        let bytesPerMinute = Double(bitsPerSecond) / 8 * 60 * 1.05
        return Int(Double(free) / bytesPerMinute)
    }

    func flash(_ message: String) {
        statusMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if self.statusMessage == message { self.statusMessage = nil }
        }
    }

    // MARK: Quadros (dataQueue)

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameCounter += 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if frameCounter % 300 == 0 {
            // Atraso entre a captura e a chegada do quadro (a estabilização Cinemática atrasa).
            let host = CMClockGetTime(CMClockGetHostTimeClock())
            let lag = CMTimeGetSeconds(CMTimeSubtract(host, pts))
            if lag.isFinite, lag > 0, lag < 10 {
                log("Atraso dos quadros: \(Int(lag * 1000)) ms")
            }
        }
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        // Segurança: o app trabalha sempre com o quadro em pé. Se a câmera mandar deitado
        // (ângulo ainda não aplicado ou não suportado), o próprio app gira.
        if image.extent.width > image.extent.height {
            image = image.oriented(.right)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            if !warnedLandscapeBuffer {
                warnedLandscapeBuffer = true
                log("Aviso: quadro chegou deitado; girando no app")
            }
        }
        let size = image.extent.size
        if size != lastBufferSize {
            lastBufferSize = size
            log("Quadro: \(Int(size.width))x\(Int(size.height))")
            DispatchQueue.main.async { self.bufferSize = size }
        }
        let layout = CropLayout(bufferSize: size)

        lock.lock()
        let autoOn = autoFrameOn && CACurrentMediaTime() > manualPanUntil
        // Automático: a faixa é calculada neste mesmo quadro. Manual: a posição do dedo no
        // instante em que este quadro foi capturado.
        let currentPan = autoOn ? panValue : pan(at: pts)
        let zebra = wantZebra
        let histo = wantHistogram
        var photo: (mode: CaptureMode, orientation: HoldOrientation)?
        if photoRequest != nil,
           !photoRequestTime.isValid || CMTimeCompare(pts, photoRequestTime) >= 0
            || CMTimeGetSeconds(Self.hostNow() - photoRequestTime) > 3 {
            photo = photoRequest
            photoRequest = nil
            photoRequestTime = .invalid
        }
        lock.unlock()

        // Troca de câmera pedida: congela este quadro e libera a troca.
        lock.lock(); let pendingSwitch = switchWork != nil; lock.unlock()
        if pendingSwitch {
            let scale = 360.0 / max(image.extent.width, 1)
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let cg = ciContext.createCGImage(small, from: small.extent)
            DispatchQueue.main.async {
                self.switchSnapshot = cg
                self.runPendingSwitchWork()
            }
        }
        if awaitingFreshFrame, !freshFrameSince.isValid || CMTimeCompare(pts, freshFrameSince) >= 0 {
            framesAfterSwitch += 1
            if framesAfterSwitch >= 4 {
                awaitingFreshFrame = false
                DispatchQueue.main.async { self.endSwitch() }
            }
        }

        if autoOn { followPerson(image, layout: layout, current: currentPan, framePTS: pts) }

        if let photo { capturePhoto(image, layout: layout, pan: currentPan, request: photo) }
        if (zebra || histo) && frameCounter % 6 == 0 {
            analyze(image, zebra: zebra, histogram: histo)
        }


        guard recordingActive, let plan else { return }
        let writers = [writerFrame, writerBand].compactMap { $0 }
        guard !writers.isEmpty else { return }
        // O arquivo começa no quadro capturado no instante do toque em gravar
        // (antes, entravam ~2 s de antes do toque) e termina no instante do toque em parar.
        if !writingStarted, requestedStart.isValid, CMTimeCompare(pts, requestedStart) < 0 { return }
        if requestedStop.isValid, CMTimeCompare(pts, requestedStop) >= 0 {
            finishWriting()
            return
        }

        if !writingStarted {
            for t in writers where !t.writer.startWriting() {
                log("ERRO startWriting \(t.name): \(t.writer.error?.localizedDescription ?? "")")
                recordingActive = false
                DispatchQueue.main.async {
                    self.uiTimer?.invalidate()
                    self.isRecording = false
                    self.flash("Erro ao gravar (Ajustes › Reportar problema)")
                }
                return
            }
            writers.forEach { $0.writer.startSession(atSourceTime: pts) }
            startTime = pts
            lastVideoTime = pts
            writingStarted = true
            captureDrops = 0
            dropReasons = [:]
            renderTotal = 0
            renderWorst = 0
            renderCount = 0
            sessionQueue.async { self.logActiveStabilization() }
            bandTravel = 0
            lastBandY = layout.videoBandRect(pan: currentPan).minY
            // Áudio já recebido desde o instante deste quadro entra no arquivo.
            audioPending = audioBacklog.filter { CMTimeCompare(CMSampleBufferGetPresentationTimeStamp($0), pts) >= 0 }
            audioBacklog = []
            if !audioPending.isEmpty {
                log("Áudio recuperado do atraso do vídeo: \(String(format: "%.2f", CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(audioPending.last!) - pts))) s")
            }
            flushAudio()
            log("Primeiro quadro: \(Int(size.width))x\(Int(size.height))")
        }

        let renderStart = CACurrentMediaTime()
        if let f = writerFrame { render(image, crop: layout.frameRect(), into: f, at: pts, mirror: plan.mirror) }
        let band = layout.videoBandRect(pan: currentPan)
        bandTravel = max(bandTravel, abs(band.minY - lastBandY))
        lastBandY = band.minY
        if let b = writerBand { render(image, crop: band, into: b, at: pts, mirror: plan.mirror) }
        lastVideoTime = pts
        let renderTime = CACurrentMediaTime() - renderStart
        renderTotal += renderTime
        renderWorst = max(renderWorst, renderTime)
        renderCount += 1

        let second = Int(CMTimeGetSeconds(CMTimeSubtract(pts, startTime)))
        if second != lastLoggedSecond {
            lastLoggedSecond = second
            let dropped = writers.reduce(0) { $0 + $1.droppedFrames }
            DispatchQueue.main.async { self.droppedFrames = dropped }
            if second % 2 == 0 {
                // Diagnóstico de qualidade: obturador lento = borrão de movimento.
                let travel = Int(bandTravel), lost = captureDrops
                bandTravel = 0
                sessionQueue.async {
                    guard let camera = self.device else { return }
                    let shutter = CMTimeGetSeconds(camera.exposureDuration)
                    log("Imagem \(second)s: obturador 1/\(Int((1 / max(shutter, 0.00001)).rounded())) • ISO \(Int(camera.iso)) • faixa até \(travel) px/quadro • câmera descartou \(lost)")
                }
            }
            if second % 10 == 0 {
                log("Gravando \(second)s • perdidos \(writers.map { "\($0.name)=\($0.droppedFrames)" }.joined(separator: " ")) • \(thermalText())")
            }
        }
    }

    private func render(_ image: CIImage, crop r: CGRect, into track: TrackWriter, at pts: CMTime, mirror: Bool) {
        guard track.writer.status == .writing else { return }
        guard track.videoInput.isReadyForMoreMediaData, let pool = track.adaptor.pixelBufferPool else {
            track.droppedFrames += 1
            return
        }
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
        guard let output else {
            track.droppedFrames += 1
            return
        }
        renderer.render(image, crop: r, into: output, size: track.storedSize, mirror: mirror, look: plan?.look?.apply)

        if track.adaptor.append(output, withPresentationTime: pts) {
            track.appendedFrames += 1
        } else {
            track.droppedFrames += 1
            if track.droppedFrames % 30 == 1 {
                log("\(track.name): append falhou • \(track.writer.error?.localizedDescription ?? "sem detalhe")")
            }
        }
    }

    /// Move a faixa suavemente em direção à pessoa (chamado a cada quadro, no dataQueue).
    /// Câmera virtual com mola criticamente amortecida (como as câmeras de jogo e os gimbals):
    /// a velocidade nunca dá salto, então o movimento entra e sai sem tranco.
    private func followPerson(_ image: CIImage, layout: CropLayout, current: CGFloat, framePTS: CMTime) {
        lock.lock(); let hold = autoHold; let front = positionShared == .front; lock.unlock()
        let upright: CGImagePropertyOrientation = hold.isLandscape ? .init(clockwise: hold.fileAngle(front: front)) : .up
        autoFramer.submit(image, at: framePTS, orientation: upright)
        let clock = CACurrentMediaTime()
        if clock - lastTrackLog > 3 {
            lastTrackLog = clock
            log("Rastreio: \(autoFramer.takeSummary()) • faixa \(String(format: "%.2f", Double(current))) • \(hold.name) • \(front ? "frontal" : "traseira")")
        }
        let goal = bandGoal(autoFramer.currentTarget(at: framePTS), layout: layout, framePTS: framePTS)
        let next = follower.step(current, goal: goal, at: framePTS)
        guard next != current else { return }
        lock.lock(); panValue = next; recordPan(next, at: framePTS); let live = liveGuide; lock.unlock()
        if live { return }       // o visor segue a guia ao vivo
        autoPanPublishCounter += 1
        if autoPanPublishCounter % 2 == 0 {
            DispatchQueue.main.async {
                self.autoUpdatingPan = true
                self.lock.lock(); let latest = self.panValue; self.lock.unlock()
                self.pan = latest
                self.autoUpdatingPan = false
            }
        }
    }

    /// Para onde a faixa deve ir (`pan`), ou nil sem ninguém à vista.
    private func bandGoal(_ target: AutoFramer.Target?, layout: CropLayout, framePTS: CMTime) -> CGFloat? {
        guard let t = target else { return nil }
        // A detecção vem de um quadro um pouco anterior: prevê onde a pessoa está agora
        // e um pouquinho à frente (o "respiro" que o operador de câmera dá na direção do movimento).
        let age = (t.time.isValid && framePTS.isValid) ? max(CMTimeGetSeconds(CMTimeSubtract(framePTS, t.time)), 0) : 0
        let lead = CGFloat(min(age + 0.08, 0.25))
        let v = abs(t.velocity) > 0.03 ? t.velocity : 0          // abaixo disso é tremor da detecção
        let center = t.center + v * lead
        let headTop = t.headTop + v * lead
        lock.lock(); let landscape = autoLandscape; lock.unlock()
        // Deitado (faixa 9:16): para quem segura, o eixo é o lado a lado → cabeça no centro.
        if landscape { return layout.pan(placing: center, at: 0.5) }
        // Em pé (faixa 16:9): cabeça um pouco acima do meio e sempre com um respiro
        // acima do cabelo (nada de cortar a testa quando o rosto está perto).
        // Calibrado no teste: 0,42 cortava a testa; cabeça inteira a 0,45 cortava a boca.
        let centered = layout.pan(placing: center, at: 0.48)
        let headroom = layout.pan(placing: headTop, at: 0.03)
        return min(centered, headroom)
    }

    /// Guia do visor com a imagem de agora (liveQueue). Mesmas regras de movimento do vídeo.
    private func handleLiveGuide(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let active = liveGuide && autoFrameOn && CACurrentMediaTime() > manualPanUntil
        let current = livePan
        let hold = autoHold, front = positionShared == .front
        lock.unlock()
        guard active, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        if image.extent.width > image.extent.height {
            image = image.oriented(.right)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        }
        liveFramer.submit(image, at: pts, orientation: hold.isLandscape ? .init(clockwise: hold.fileAngle(front: front)) : .up)
        let clock = CACurrentMediaTime()
        if clock - lastLiveLog > 3 {
            lastLiveLog = clock
            let lag = Int(CMTimeGetSeconds(CMTimeSubtract(Self.hostNow(), pts)) * 1000)
            log("Guia ao vivo: \(liveFramer.takeSummary()) • guia \(String(format: "%.2f", Double(current))) • atraso \(lag) ms • \(Int(image.extent.width))×\(Int(image.extent.height))")
        }
        let goal = bandGoal(liveFramer.currentTarget(at: pts), layout: CropLayout(bufferSize: image.extent.size), framePTS: pts)
        let next = liveFollower.step(current, goal: goal, at: pts)
        guard next != current else { return }
        lock.lock()
        let stillActive = liveGuide && autoFrameOn && CACurrentMediaTime() > manualPanUntil
        if stillActive { livePan = next }
        lock.unlock()
        guard stillActive else { return }
        livePublishCounter += 1
        guard livePublishCounter % 2 == 0 else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let show = self.liveGuide && self.autoFrameOn && CACurrentMediaTime() > self.manualPanUntil
            let latest = self.livePan
            self.lock.unlock()
            guard show, self.pan != latest else { return }
            self.autoUpdatingPan = true
            self.pan = latest
            self.autoUpdatingPan = false
        }
    }

    /// Miniatura ao vivo da faixa (do jeito que aparece no visor).
    private func makeMiniPreview(_ image: CIImage, crop r: CGRect) {
        // No máximo ~15 por segundo e nunca mais de uma esperando a tela: sem atraso acumulado.
        let now = CACurrentMediaTime()
        lock.lock()
        let skip = miniBusy || now - lastMiniTime < 1.0 / 15
        if !skip { miniBusy = true; lastMiniTime = now }
        lock.unlock()
        if skip { return }
        let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
        var small = image.cropped(to: ciRect)
        let scale = 240.0 / max(small.extent.width, small.extent.height, 1)
        small = small.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(small, from: small.extent) else {
            lock.lock(); miniBusy = false; lock.unlock()
            return
        }
        DispatchQueue.main.async {
            self.mini.image = cg
            self.lock.lock(); self.miniBusy = false; self.lock.unlock()
        }
    }

    private func analyze(_ image: CIImage, zebra: Bool, histogram: Bool) {
        let scale = 72.0 / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(small, from: small.extent) else { return }
        guard let result = FrameAnalyzer.analyze(cg, zebra: zebra, histogram: histogram) else { return }
        DispatchQueue.main.async {
            if zebra { self.zebraImage = result.zebra }
            if histogram { self.histogram = result.histogram }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer, connection: AVCaptureConnection) {
        let now = Date()
        if now.timeIntervalSince(lastAudioPublish) > 0.08 {
            lastAudioPublish = now
            if let power = connection.audioChannels.first?.averagePowerLevel {
                let level = max(0, min(1, (power + 50) / 50))
                DispatchQueue.main.async { self.audioLevel = level }
            }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard recordingActive, writingStarted else {
            // Guarda os últimos 4 s: o primeiro quadro do vídeo pode ser de até alguns segundos atrás.
            // Cópia própria: segurar os buffers da câmera esgotaria o estoque dela.
            audioBacklog.append(Self.copyAudio(sampleBuffer) ?? sampleBuffer)
            while let first = audioBacklog.first,
                  CMTimeGetSeconds(pts - CMSampleBufferGetPresentationTimeStamp(first)) > 4 {
                audioBacklog.removeFirst()
            }
            return
        }
        guard CMTimeCompare(pts, startTime) >= 0 else { return }
        if requestedStop.isValid, CMTimeCompare(pts, requestedStop) >= 0 { return }
        audioPending.append(sampleBuffer)
        flushAudio()
    }

    /// Copia um bloco de áudio PCM para memória do app.
    private static func copyAudio(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sb),
              let format = CMSampleBufferGetFormatDescription(sb) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var copy: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                 blockLength: length, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &copy) == noErr,
              let copy else { return nil }
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(copy, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: pointer) == noErr
        else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: copy, formatDescription: format,
            sampleCount: CMSampleBufferGetNumSamples(sb),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sb),
            packetDescriptions: nil, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }

    /// Envia o áudio na ordem; o que a trilha ainda não aceitou espera o próximo bloco.
    private func flushAudio() {
        let tracks = [writerFrame, writerBand].compactMap { $0 }
            .filter { $0.writer.status == .writing && $0.audioInput != nil }
        guard !tracks.isEmpty else { audioPending = []; return }
        while let next = audioPending.first {
            guard tracks.allSatisfy({ $0.audioInput!.isReadyForMoreMediaData }) else { break }
            tracks.forEach { $0.audioInput!.append(next) }
            audioPending.removeFirst()
        }
        if audioPending.count > 400 { audioPending.removeFirst(audioPending.count - 400) }
    }

    // MARK: Sistema

    private func observeSystemEvents() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            log("ERRO da sessão: \(error?.localizedDescription ?? "?")")
            guard let self else { return }
            self.stopForSystem("A câmera parou")
            self.sessionQueue.async {
                // Com calma: se a câmera continuar falhando, não fica tentando sem parar.
                Thread.sleep(forTimeInterval: 1)
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { [weak self] note in
            log("Câmera interrompida: \(String(describing: note.userInfo))")
            let raw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let text: String
            switch raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
            case .videoDeviceNotAvailableInBackground: text = "Você saiu do app"
            case .audioDeviceInUseByAnotherClient: text = "Ligação ou outro app usou o microfone"
            case .videoDeviceInUseByAnotherClient: text = "Outro app usou a câmera"
            case .videoDeviceNotAvailableDueToSystemPressure: text = "iPhone quente demais"
            default: text = "Câmera interrompida"
            }
            self?.stopForSystem(text)
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { _ in
            log("Interrupção terminou")
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateThermal()
            log("Temperatura: \(self?.thermalText() ?? "?")")
            if ProcessInfo.processInfo.thermalState == .critical { self?.stopForSystem("iPhone quente demais") }
        }
        nc.addObserver(forName: Notification.Name("UIApplicationDidEnterBackgroundNotification"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.isRecording {
                log("App foi para segundo plano: encerrando gravação")
                Task { @MainActor in self.stopRecording(immediately: true) }
            } else if self.isBusy {
                // Estava esperando os últimos quadros atrasados: fecha já.
                self.dataQueue.async { self.finishWriting() }
            }
        }
    }

    private func updateThermal() {
        thermal = thermalText()
    }

    private func thermalText() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Morno"
        case .serious: return "Quente"
        case .critical: return "Crítico"
        @unknown default: return "?"
        }
    }
}

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            handleVideo(sampleBuffer)
        } else if output === liveOutput {
            lookView?.show(sampleBuffer, mirrored: positionSnapshot == .front)
            handleLiveGuide(sampleBuffer)
        } else if output === audioOutput {
            handleAudio(sampleBuffer, connection: connection)
        }
    }

    /// A câmera descartou um quadro (o processamento não deu conta): vira salto no movimento.
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === videoOutput else { return }
        captureDrops += 1
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                     attachmentModeOut: nil) as? String ?? "sem motivo"
        dropReasons[reason, default: 0] += 1
    }
}
