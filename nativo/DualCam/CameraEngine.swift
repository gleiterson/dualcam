import AVFoundation
import CoreImage
import Photos
import UIKit

// MARK: - Tipos publicados para a interface

struct ZoomStop: Identifiable, Equatable {
    let label: String      // ".5", "1", "2"
    let factor: CGFloat    // videoZoomFactor do aparelho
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

enum RecordingFiles {
    static var folder: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Gravacoes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: date)
    }
}

// MARK: - Motor

/// Uma câmera, um fluxo de imagens, dois recortes, dois arquivos.
final class CameraEngine: NSObject, ObservableObject {

    // Estado publicado (sempre alterado na main thread)
    @Published var bufferSize = CGSize(width: 3840, height: 2160)
    @Published var isRecording = false
    @Published var isBusy = false
    @Published var elapsed: TimeInterval = 0
    @Published var statusMessage: String?
    @Published var position: AVCaptureDevice.Position = .back
    @Published var caps = CameraCaps()
    @Published var manual = ManualState()
    @Published var zoomLabel = "1"
    @Published var torchOn = false
    @Published var audioLevel: Float = 0
    @Published var thermal = "Normal"
    @Published var histogram: [Float] = []
    @Published var zebraImage: CGImage?
    @Published var miniPreview: CGImage?
    @Published var lastThumbnail: UIImage?
    @Published var review: ReviewData?
    @Published var droppedFrames = 0
    @Published var configVersion = 0
    @Published var pan: CGFloat = 0.5 {
        didSet {
            lock.lock(); panValue = pan; lock.unlock()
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
    private var config = CaptureSettings()         // cópia do sessionQueue
    private var uiSettings = CaptureSettings()     // cópia da main
    private var isStarted = false
    private var zoomBase: CGFloat = 1

    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Compartilhado entre filas (protegido por lock)
    private let lock = NSLock()
    private var panValue: CGFloat = 0.5
    private var wantZebra = false
    private var wantHistogram = false
    private var photoRequest: (vertical: Bool, horizontal: Bool)?

    // Gravação (somente no dataQueue)
    private var writerV: TrackWriter?
    private var writerH: TrackWriter?
    private var recordingActive = false
    private var writingStarted = false
    private var startTime: CMTime = .invalid
    private var lastLoggedSecond = -1
    private var frameCounter = 0
    private var lastBufferSize = CGSize.zero
    private var lastAudioPublish = Date.distantPast

    private var uiTimer: Timer?
    private var recordStartDate: Date?

    // MARK: Início

    @MainActor
    func start(settings: CaptureSettings) async {
        uiSettings = settings
        pan = settings.bandStart.pan
        setAnalysis(zebra: settings.zebra, histogram: settings.histogram)
        log("DualCam 0.2 • \(UIDevice.current.model) • iOS \(UIDevice.current.systemVersion)")
        let videoOK = await AVCaptureDevice.requestAccess(for: .video)
        let audioOK = await AVCaptureDevice.requestAccess(for: .audio)
        log("Permissões: câmera=\(videoOK) microfone=\(audioOK)")
        guard videoOK else {
            statusMessage = "Sem permissão de câmera. Libere em Ajustes > DualCam."
            return
        }
        if !audioOK { log("Sem permissão de microfone: gravando sem som") }
        observeSystemEvents()
        updateThermal()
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
        if old.bandStart != new.bandStart { pan = new.bandStart.pan }
        guard isStarted else { return }
        let needsReconfig = old.sensor != new.sensor || old.fps != new.fps
            || old.stabilization != new.stabilization || old.microphone != new.microphone
        sessionQueue.async {
            self.config = new
            if needsReconfig { self.reconfigure() }
        }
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
        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        session.commitConfiguration()
    }

    private func findCamera(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
            : [.builtInTrueDepthCamera, .builtInWideAngleCamera]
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
            if let old = videoInput { session.removeInput(old); videoInput = nil }
            if let camera = findCamera(wantedPosition),
               let input = try? AVCaptureDeviceInput(device: camera),
               session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
                device = camera
                log("Câmera: \(camera.localizedName) (\(wantedPosition == .back ? "traseira" : "frontal"))")
                logFormats(of: camera)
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

        applyFormat()
        applyStabilization()
        session.commitConfiguration()
        refreshCaps()
        DispatchQueue.main.async { self.configVersion += 1 }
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
        func ratio(_ f: AVCaptureDevice.Format) -> Double {
            let d = dims(f)
            return Double(d.width) / Double(max(d.height, 1))
        }
        func pixels(_ f: AVCaptureDevice.Format) -> Int {
            let d = dims(f)
            return Int(d.width) * Int(d.height)
        }

        var chosen: AVCaptureDevice.Format?
        switch config.sensor {
        case .uhd16x9:
            chosen = candidates.first { dims($0).width == 3840 && dims($0).height == 2160 }
                ?? candidates.filter { abs(ratio($0) - 16.0 / 9.0) < 0.02 && dims($0).width <= 3840 }
                    .max { pixels($0) < pixels($1) }
        case .full4x3:
            chosen = candidates.filter { abs(ratio($0) - 4.0 / 3.0) < 0.02 && dims($0).width <= 4032 }
                .max { pixels($0) < pixels($1) }
        }
        if chosen == nil {
            chosen = candidates.filter { dims($0).width <= 4032 }.max { pixels($0) < pixels($1) }
            log("Aviso: formato \(config.sensor.rawValue) a \(fps)fps não existe nesta câmera — usando o maior disponível")
        }
        guard let format = chosen else {
            log("ERRO: nenhum formato a \(fps)fps")
            return
        }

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
            camera.videoZoomFactor = min(max(zoomBase, camera.minAvailableVideoZoomFactor), camera.maxAvailableVideoZoomFactor)
            camera.unlockForConfiguration()
        } catch {
            log("ERRO ao configurar formato: \(error.localizedDescription)")
            return
        }

        let d = dims(format)
        let size = CGSize(width: CGFloat(d.width), height: CGFloat(d.height))
        let layout = CropLayout(bufferSize: size)
        log("Formato: \(d.width)x\(d.height) @\(fps)fps • 9:16 usa \(layout.verticalSourceText) • 16:9 usa \(layout.horizontalSourceText)")
        DispatchQueue.main.async {
            self.bufferSize = size
            self.zoomLabel = "1"
        }
    }

    private func applyStabilization() {
        guard let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported else {
            log("Estabilização: não suportada")
            return
        }
        var mode = config.stabilization.avMode
        if let format = device?.activeFormat, !format.isVideoStabilizationModeSupported(mode) {
            log("Estabilização \(config.stabilization.rawValue) não suportada neste formato — usando padrão")
            mode = format.isVideoStabilizationModeSupported(.standard) ? .standard : .off
        }
        connection.preferredVideoStabilizationMode = mode
        log("Estabilização: \(config.stabilization.rawValue)")
    }

    private func logFormats(of camera: AVCaptureDevice) {
        var seen = Set<String>()
        var lines: [String] = []
        for f in camera.formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let fps = Int(f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            let key = "\(d.width)x\(d.height) até \(fps)fps"
            if seen.insert(key).inserted { lines.append(key) }
        }
        log("\(camera.localizedName) — \(lines.count) formatos: " + lines.joined(separator: ", "))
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

        // Zoom: na câmera virtual, fator 1 = ultra-angular (.5x) e o primeiro "switch over" = lente principal (1x)
        var stops: [ZoomStop] = []
        let base = zoomBase
        let maxZ = camera.maxAvailableVideoZoomFactor
        let minZ = camera.minAvailableVideoZoomFactor
        let wanted: [(String, CGFloat)] = [(".5", 0.5), ("1", 1), ("2", 2), ("3", 3)]
        for (label, mult) in wanted {
            let factor = base * mult
            if factor >= minZ - 0.01 && factor <= maxZ + 0.01 && stops.count < 3 {
                stops.append(ZoomStop(label: label, factor: factor))
            }
        }
        c.zoomStops = stops

        var m = ManualState()
        m.ev = camera.exposureTargetBias
        m.iso = camera.iso
        m.shutter = CMTimeGetSeconds(camera.exposureDuration)
        let temp = camera.temperatureAndTintValues(for: camera.deviceWhiteBalanceGains).temperature
        m.kelvin = temp.isFinite ? temp : 5600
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
        guard !isRecording else { return }
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        position = next
        torchOn = false
        sessionQueue.async {
            self.positionStorage = next
            self.reconfigure()
        }
    }

    func setZoom(_ stop: ZoomStop) {
        zoomLabel = stop.label
        sessionQueue.async {
            self.withDevice { camera in
                let z = min(max(stop.factor, camera.minAvailableVideoZoomFactor), camera.maxAvailableVideoZoomFactor)
                camera.ramp(toVideoZoomFactor: z, withRate: 8)
            }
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

    func focus(at devicePoint: CGPoint) {
        manual.focusAuto = true
        manual.exposureAuto = true
        manual.aeafLocked = false
        sessionQueue.async {
            self.withDevice { camera in
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = devicePoint
                    camera.focusMode = .autoFocus
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = devicePoint
                    camera.exposureMode = .autoExpose
                }
            }
        }
        // Depois de focar no ponto, volta ao contínuo
        sessionQueue.asyncAfter(deadline: .now() + 1.2) {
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
                var g = camera.deviceWhiteBalanceGains(for: values)
                let maxG = camera.maxWhiteBalanceGain
                g.redGain = min(max(g.redGain, 1), maxG)
                g.greenGain = min(max(g.greenGain, 1), maxG)
                g.blueGain = min(max(g.blueGain, 1), maxG)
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

    func toggleAEAFLock() {
        let lockIt = !manual.aeafLocked
        manual.aeafLocked = lockIt
        sessionQueue.async {
            self.withDevice { camera in
                if lockIt {
                    if camera.isExposureModeSupported(.locked) { camera.exposureMode = .locked }
                    if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
                } else {
                    if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
                    if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                }
            }
        }
        flash(lockIt ? "Exposição e foco travados" : "Exposição e foco automáticos")
    }

    private func withDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let camera = device else { return }
        do {
            try camera.lockForConfiguration()
            body(camera)
            camera.unlockForConfiguration()
        } catch {
            log("ERRO ao ajustar a câmera: \(error.localizedDescription)")
        }
    }

    // MARK: Foto dupla

    func takePhoto(mode: CaptureMode) {
        let v = mode != .horizontal
        let h = mode != .vertical
        lock.lock(); snapshotStorage = uiSettings; photoRequest = (v, h); lock.unlock()
    }

    private func capturePhoto(_ image: CIImage, layout: CropLayout, pan: CGFloat, request: (vertical: Bool, horizontal: Bool)) {
        let stamp = RecordingFiles.stamp()
        var crops: [(String, String, CGRect)] = []
        if request.vertical { crops.append(("9:16", "vertical_9x16", layout.verticalRect())) }
        if request.horizontal { crops.append(("16:9", "horizontal_16x9", layout.horizontalRect(pan: pan))) }

        var images: [(String, String, CGImage)] = []
        for (format, suffix, r) in crops {
            let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
            let oriented = image.cropped(to: ciRect).oriented(.right)
            if let cg = ciContext.createCGImage(oriented, from: oriented.extent) {
                images.append((format, suffix, cg))
            }
        }
        DispatchQueue.main.async { self.flashScreenFeedback() }

        let settings = uiSettingsSnapshot()
        saveQueue.async {
            var items: [ReviewItem] = []
            for (format, suffix, cg) in images {
                guard let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.92) else { continue }
                let url = RecordingFiles.folder.appendingPathComponent("DualCam_\(stamp)_\(suffix).jpg")
                do {
                    try data.write(to: url)
                    items.append(ReviewItem(url: url, isVideo: false, format: format))
                    log("Foto \(format): \(cg.width)x\(cg.height)")
                } catch {
                    log("ERRO ao salvar foto: \(error.localizedDescription)")
                }
            }
            self.finish(items: items, settings: settings, wasRecording: false)
        }
    }

    @MainActor
    private func flashScreenFeedback() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }

    private func uiSettingsSnapshot() -> CaptureSettings {
        lock.lock(); defer { lock.unlock() }
        return snapshotStorage
    }
    private var snapshotStorage = CaptureSettings()

    // MARK: Gravação

    @MainActor
    func startRecording() {
        guard !isRecording, !isBusy else { return }
        isBusy = true
        let s = uiSettings
        lock.lock(); snapshotStorage = s; lock.unlock()

        dataQueue.async {
            let folder = RecordingFiles.folder
            let stamp = RecordingFiles.stamp()
            let audioSettings: [String: Any]? = s.microphone
                ? self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) as? [String: Any]
                : nil
            let rotate = CGAffineTransform(rotationAngle: .pi / 2)
            do {
                if s.mode.recordsVertical {
                    self.writerV = try TrackWriter(
                        name: "9:16",
                        url: folder.appendingPathComponent("DualCam_\(stamp)_vertical_9x16.mp4"),
                        storedSize: CropLayout.storedSize(vertical: true, resolution: s.resolution),
                        codec: s.codec, bitrate: s.bitrate, frameRate: s.fps,
                        transform: rotate, audioSettings: audioSettings)
                }
                if s.mode.recordsHorizontal {
                    self.writerH = try TrackWriter(
                        name: "16:9",
                        url: folder.appendingPathComponent("DualCam_\(stamp)_horizontal_16x9.mp4"),
                        storedSize: CropLayout.storedSize(vertical: false, resolution: s.resolution),
                        codec: s.codec, bitrate: s.bitrate, frameRate: s.fps,
                        transform: rotate, audioSettings: audioSettings)
                }
            } catch {
                log("ERRO ao preparar arquivos: \(error.localizedDescription)")
                self.writerV = nil
                self.writerH = nil
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.flash("Erro ao iniciar (veja os logs)")
                }
                return
            }
            self.writingStarted = false
            self.startTime = .invalid
            self.lastLoggedSecond = -1
            self.recordingActive = true
            log("Gravação: \(s.mode.rawValue) • \(s.resolution.rawValue) \(s.fps)fps • \(s.codec.rawValue) • \(s.bitrate / 1_000_000) Mbps • áudio=\(audioSettings != nil)")

            DispatchQueue.main.async {
                self.isBusy = false
                self.isRecording = true
                self.elapsed = 0
                self.droppedFrames = 0
                self.recordStartDate = Date()
                UIApplication.shared.isIdleTimerDisabled = true
                self.uiTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    guard let self, let start = self.recordStartDate else { return }
                    self.elapsed = Date().timeIntervalSince(start)
                }
            }
        }
    }

    @MainActor
    func stopRecording() {
        guard isRecording, !isBusy else { return }
        isBusy = true
        uiTimer?.invalidate()
        uiTimer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let settings = uiSettings

        dataQueue.async {
            self.recordingActive = false
            let writers = [self.writerV, self.writerH].compactMap { $0 }
            self.writerV = nil
            self.writerH = nil

            guard self.writingStarted else {
                writers.forEach { $0.writer.cancelWriting() }
                log("Gravação cancelada: nenhum quadro chegou")
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.isRecording = false
                    self.miniPreview = nil
                    self.flash("Nada foi gravado (veja os logs)")
                }
                return
            }

            let group = DispatchGroup()
            for t in writers {
                t.videoInput.markAsFinished()
                t.audioInput?.markAsFinished()
                group.enter()
                t.writer.finishWriting { group.leave() }
            }
            group.notify(queue: self.saveQueue) {
                var items: [ReviewItem] = []
                for t in writers {
                    if t.writer.status == .completed {
                        let bytes = (try? FileManager.default.attributesOfItem(atPath: t.url.path)[.size] as? Int) ?? 0
                        log("\(t.name): OK • \(t.appendedFrames) quadros • \(t.droppedFrames) perdidos • \(bytes / 1_000_000) MB")
                        items.append(ReviewItem(url: t.url, isVideo: true, format: t.name))
                    } else {
                        log("\(t.name): FALHOU • \(t.writer.error?.localizedDescription ?? "sem detalhe")")
                    }
                }
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.isRecording = false
                    self.miniPreview = nil
                }
                self.finish(items: items, settings: settings, wasRecording: true)
            }
        }
    }

    /// Salva na galeria (se ligado), apaga do app (se pedido) e abre a revisão.
    private func finish(items: [ReviewItem], settings: CaptureSettings, wasRecording: Bool) {
        guard !items.isEmpty else {
            DispatchQueue.main.async { self.flash("Falha ao gravar (veja os logs)") }
            return
        }
        let present: (Bool, String) -> Void = { saved, message in
            DispatchQueue.main.async {
                self.review = ReviewData(items: items, savedToPhotos: saved, message: message)
                self.refreshThumbnail()
            }
        }
        guard settings.saveToPhotos else {
            present(false, "Guardado no app (Arquivos › DualCam)")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                log("Sem permissão para salvar na galeria")
                present(false, "Sem acesso à galeria — guardado no app")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for item in items {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: item.isVideo ? .video : .photo, fileURL: item.url, options: nil)
                }
            }) { success, error in
                if success {
                    log("Salvo na galeria: \(items.map { $0.url.lastPathComponent }.joined(separator: ", "))")
                    let n = items.count
                    let what = items.first?.isVideo == true ? (n > 1 ? "\(n) vídeos" : "Vídeo") : (n > 1 ? "\(n) fotos" : "Foto")
                    present(true, "\(what) na galeria ✓")
                    if !settings.keepInApp {
                        // A revisão ainda usa os arquivos: apaga depois de um tempo.
                        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
                            for item in items { try? FileManager.default.removeItem(at: item.url) }
                        }
                    }
                } else {
                    log("ERRO ao salvar na galeria: \(error?.localizedDescription ?? "?")")
                    present(false, "Erro ao salvar na galeria — guardado no app")
                }
            }
        }
    }

    func refreshThumbnail() {
        saveQueue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: RecordingFiles.folder,
                                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let newest = files
                .filter { ["mp4", "jpg"].contains($0.pathExtension.lowercased()) }
                .max { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da < db
                }
            guard let url = newest else {
                DispatchQueue.main.async { self.lastThumbnail = nil }
                return
            }
            let image = Thumbnails.make(for: url, maxSide: 160)
            DispatchQueue.main.async { self.lastThumbnail = image }
        }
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
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        if size != lastBufferSize {
            lastBufferSize = size
            DispatchQueue.main.async { self.bufferSize = size }
        }
        let layout = CropLayout(bufferSize: size)

        lock.lock()
        let currentPan = panValue
        let zebra = wantZebra
        let histo = wantHistogram
        let photo = photoRequest
        photoRequest = nil
        lock.unlock()

        let image = CIImage(cvPixelBuffer: pixelBuffer)

        if let photo { capturePhoto(image, layout: layout, pan: currentPan, request: photo) }
        if (zebra || histo) && frameCounter % 6 == 0 {
            analyze(image, zebra: zebra, histogram: histo)
        }

        guard recordingActive else { return }
        let writers = [writerV, writerH].compactMap { $0 }
        guard !writers.isEmpty else { return }

        if !writingStarted {
            for t in writers where !t.writer.startWriting() {
                log("ERRO startWriting \(t.name): \(t.writer.error?.localizedDescription ?? "")")
                recordingActive = false
                DispatchQueue.main.async {
                    self.uiTimer?.invalidate()
                    self.isRecording = false
                    self.flash("Erro ao gravar (veja os logs)")
                }
                return
            }
            writers.forEach { $0.writer.startSession(atSourceTime: pts) }
            startTime = pts
            writingStarted = true
            log("Primeiro quadro: \(Int(size.width))x\(Int(size.height))")
        }

        if let v = writerV { render(image, crop: layout.verticalRect(), into: v, at: pts) }
        if let h = writerH {
            let r = layout.horizontalRect(pan: currentPan)
            render(image, crop: r, into: h, at: pts)
            if frameCounter % 3 == 0 { makeMiniPreview(image, crop: r) }
        }

        let second = Int(CMTimeGetSeconds(CMTimeSubtract(pts, startTime)))
        if second != lastLoggedSecond {
            lastLoggedSecond = second
            let dropped = writers.reduce(0) { $0 + $1.droppedFrames }
            DispatchQueue.main.async { self.droppedFrames = dropped }
            if second % 10 == 0 {
                log("Gravando \(second)s • perdidos \(writers.map { "\($0.name)=\($0.droppedFrames)" }.joined(separator: " ")) • \(thermalText())")
            }
        }
    }

    private func render(_ image: CIImage, crop r: CGRect, into track: TrackWriter, at pts: CMTime) {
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
        // Core Image tem origem embaixo à esquerda: inverte o Y do recorte.
        let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
        let sx = track.storedSize.width / ciRect.width
        let sy = track.storedSize.height / ciRect.height
        let cropped = image
            .cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        ciContext.render(cropped, to: output, bounds: CGRect(origin: .zero, size: track.storedSize), colorSpace: colorSpace)

        if track.adaptor.append(output, withPresentationTime: pts) {
            track.appendedFrames += 1
        } else {
            track.droppedFrames += 1
            if track.droppedFrames % 30 == 1 {
                log("\(track.name): append falhou • \(track.writer.error?.localizedDescription ?? "sem detalhe")")
            }
        }
    }

    private func makeMiniPreview(_ image: CIImage, crop r: CGRect) {
        let ciRect = CGRect(x: r.minX, y: image.extent.height - r.maxY, width: r.width, height: r.height)
        var small = image.cropped(to: ciRect).oriented(.right)
        let scale = 240.0 / max(small.extent.width, 1)
        small = small.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(small, from: small.extent) else { return }
        DispatchQueue.main.async { self.miniPreview = cg }
    }

    private func analyze(_ image: CIImage, zebra: Bool, histogram: Bool) {
        var portrait = image.oriented(.right)
        let scale = 72.0 / max(portrait.extent.width, 1)
        portrait = portrait.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(portrait, from: portrait.extent) else { return }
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
        guard recordingActive, writingStarted else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard CMTimeCompare(pts, startTime) >= 0 else { return }
        for track in [writerV, writerH] {
            guard let track, track.writer.status == .writing,
                  let input = track.audioInput, input.isReadyForMoreMediaData else { continue }
            input.append(sampleBuffer)
        }
    }

    // MARK: Sistema

    private func observeSystemEvents() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            log("ERRO da sessão: \(error?.localizedDescription ?? "?")")
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { note in
            log("Câmera interrompida: \(String(describing: note.userInfo))")
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { _ in
            log("Interrupção terminou")
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateThermal()
            log("Temperatura: \(self?.thermalText() ?? "?")")
        }
        nc.addObserver(forName: Notification.Name("UIApplicationDidEnterBackgroundNotification"), object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isRecording else { return }
            log("App foi para segundo plano: encerrando gravação")
            Task { @MainActor in self.stopRecording() }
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
        } else if output === audioOutput {
            handleAudio(sampleBuffer, connection: connection)
        }
    }
}
