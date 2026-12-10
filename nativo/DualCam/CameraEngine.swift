import AVFoundation
import CoreImage
import Photos
import UIKit

enum SensorMode: String, CaseIterable, Identifiable {
    case uhd16x9 = "4K 16:9"
    case full4x3 = "4:3 (sensor inteiro)"
    var id: String { rawValue }
}

/// Motor de gravação: uma câmera, um fluxo de imagens, dois recortes, dois arquivos.
final class CameraEngine: NSObject, ObservableObject {

    // MARK: Estado publicado para a interface (sempre alterado na main thread)

    @Published var bufferSize = CGSize(width: 3840, height: 2160)
    @Published var isRecording = false
    @Published var isBusy = false
    @Published var elapsed: TimeInterval = 0
    @Published var statusMessage: String?
    @Published var sensorMode: SensorMode = .uhd16x9
    @Published var codec: CodecChoice = .h264
    @Published var pan: CGFloat = 0.5 {
        didSet {
            panLock.lock()
            panValue = pan
            panLock.unlock()
        }
    }

    let session = AVCaptureSession()

    // MARK: Internos

    private let frameRate = 30
    private let bitrate1080p = 16_000_000

    private let sessionQueue = DispatchQueue(label: "dualcam.session")
    private let dataQueue = DispatchQueue(label: "dualcam.data", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var device: AVCaptureDevice?
    private var isConfigured = false

    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private let panLock = NSLock()
    private var panValue: CGFloat = 0.5

    // Estado da gravação — acessado apenas no dataQueue
    private var writerVertical: TrackWriter?
    private var writerHorizontal: TrackWriter?
    private var recordingActive = false
    private var writingStarted = false
    private var startTime: CMTime = .invalid
    private var lastLoggedSecond = -1

    private var uiTimer: Timer?
    private var recordStartDate: Date?

    // MARK: Inicialização

    @MainActor
    func start() async {
        log("App iniciado • \(UIDevice.current.model) • iOS \(UIDevice.current.systemVersion)")
        let videoOK = await AVCaptureDevice.requestAccess(for: .video)
        let audioOK = await AVCaptureDevice.requestAccess(for: .audio)
        log("Permissões: câmera=\(videoOK) microfone=\(audioOK)")
        guard videoOK else {
            await MainActor.run { self.statusMessage = "Sem permissão de câmera. Libere em Ajustes > DualCam." }
            return
        }
        observeSystemEvents()
        sessionQueue.async { self.configureSession(withAudio: audioOK) }
    }

    private func configureSession(withAudio: Bool) {
        guard !isConfigured else {
            if !session.isRunning { session.startRunning() }
            return
        }
        session.beginConfiguration()

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            session.commitConfiguration()
            log("ERRO: não consegui abrir a câmera traseira")
            return
        }
        session.addInput(input)
        device = camera

        if withAudio,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
        } else {
            log("Aviso: gravando sem microfone")
        }

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        } else {
            log("ERRO: não consegui adicionar a saída de vídeo")
        }

        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }

        logFormats(of: camera, title: "Câmera traseira (grande-angular)")
        if let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
            logFormats(of: front, title: "Câmera frontal (para a próxima versão)")
        }

        if session.canSetSessionPreset(.inputPriority) {
            session.sessionPreset = .inputPriority
        }
        applyFormat(for: sensorMode)

        if let connection = videoOutput.connection(with: .video),
           connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .standard
            log("Estabilização: standard")
        }

        session.commitConfiguration()
        session.startRunning()
        isConfigured = true
        log("Sessão rodando: \(session.isRunning)")
    }

    // MARK: Formato do sensor

    /// Escolhe o formato da câmera conforme o modo e atualiza `bufferSize`.
    /// Precisa rodar no sessionQueue.
    private func applyFormat(for mode: SensorMode) {
        guard let camera = device else { return }

        let candidates = camera.formats.filter { format in
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let fpsOK = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(frameRate) }
            return subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange && fpsOK
        }

        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        func ratio(_ f: AVCaptureDevice.Format) -> Double {
            let d = dims(f)
            return Double(d.width) / Double(max(d.height, 1))
        }

        var chosen: AVCaptureDevice.Format?
        switch mode {
        case .uhd16x9:
            chosen = candidates.first { dims($0).width == 3840 && dims($0).height == 2160 }
                ?? candidates.filter { abs(ratio($0) - 16.0 / 9.0) < 0.01 && dims($0).width <= 3840 }
                    .max { dims($0).width < dims($1).width }
        case .full4x3:
            chosen = candidates.filter { abs(ratio($0) - 4.0 / 3.0) < 0.01 && dims($0).width <= 4032 }
                .max { dims($0).width < dims($1).width }
        }

        guard let format = chosen else {
            log("Aviso: nenhum formato para \(mode.rawValue) a \(frameRate)fps — mantendo o atual")
            return
        }

        do {
            try camera.lockForConfiguration()
            camera.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
            if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            camera.unlockForConfiguration()
        } catch {
            log("ERRO ao configurar formato: \(error.localizedDescription)")
            return
        }

        let d = dims(format)
        log("Formato ativo: \(d.width)x\(d.height) @\(frameRate)fps (\(mode.rawValue))")
        let size = CGSize(width: CGFloat(d.width), height: CGFloat(d.height))
        let layout = CropLayout(bufferSize: size)
        log("Fonte real → 9:16 usa \(layout.verticalSourceText) px • 16:9 usa \(layout.horizontalSourceText) px")
        DispatchQueue.main.async { self.bufferSize = size }
    }

    func setSensorMode(_ mode: SensorMode) {
        guard !isRecording else { return }
        sensorMode = mode
        sessionQueue.async { self.applyFormat(for: mode) }
    }

    private func logFormats(of camera: AVCaptureDevice, title: String) {
        var seen = Set<String>()
        var lines: [String] = []
        for f in camera.formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let fps = Int(f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            let key = "\(d.width)x\(d.height) \(fourCC(sub)) até \(fps)fps"
            if seen.insert(key).inserted { lines.append(key) }
        }
        log("\(title) — \(lines.count) formatos:\n  " + lines.joined(separator: "\n  "))
    }

    private func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff), UInt8((code >> 8) & 0xff), UInt8(code & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
    }

    // MARK: Foco

    func focus(at devicePoint: CGPoint) {
        sessionQueue.async {
            guard let camera = self.device else { return }
            do {
                try camera.lockForConfiguration()
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = devicePoint
                    camera.focusMode = .continuousAutoFocus
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = devicePoint
                    camera.exposureMode = .continuousAutoExposure
                }
                camera.unlockForConfiguration()
            } catch {
                log("ERRO no foco: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Gravação

    @MainActor
    func startRecording() {
        guard !isRecording, !isBusy else { return }
        isBusy = true
        let codec = self.codec

        dataQueue.async {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Gravacoes", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let stamp: String = {
                let f = DateFormatter()
                f.dateFormat = "yyyyMMdd_HHmmss"
                return f.string(from: Date())
            }()

            let audioSettings = self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) as? [String: Any]
            let rotate = CGAffineTransform(rotationAngle: .pi / 2)

            do {
                self.writerVertical = try TrackWriter(
                    name: "9:16",
                    url: folder.appendingPathComponent("DualCam_\(stamp)_vertical_9x16.mp4"),
                    storedSize: CropLayout.verticalStoredSize,
                    codec: codec, bitrate: self.bitrate1080p, frameRate: self.frameRate,
                    transform: rotate, audioSettings: audioSettings)
                self.writerHorizontal = try TrackWriter(
                    name: "16:9",
                    url: folder.appendingPathComponent("DualCam_\(stamp)_horizontal_16x9.mp4"),
                    storedSize: CropLayout.horizontalStoredSize,
                    codec: codec, bitrate: self.bitrate1080p, frameRate: self.frameRate,
                    transform: rotate, audioSettings: audioSettings)
            } catch {
                log("ERRO ao preparar arquivos: \(error.localizedDescription)")
                self.writerVertical = nil
                self.writerHorizontal = nil
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.flash("Erro ao iniciar gravação (veja os logs)")
                }
                return
            }

            self.writingStarted = false
            self.startTime = .invalid
            self.lastLoggedSecond = -1
            self.recordingActive = true
            log("Gravação iniciada • \(codec.rawValue) • áudio=\(audioSettings != nil)")

            DispatchQueue.main.async {
                self.isBusy = false
                self.isRecording = true
                self.elapsed = 0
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

        dataQueue.async {
            self.recordingActive = false
            let writers = [self.writerVertical, self.writerHorizontal].compactMap { $0 }
            self.writerVertical = nil
            self.writerHorizontal = nil

            guard self.writingStarted else {
                writers.forEach { $0.writer.cancelWriting() }
                log("Gravação cancelada: nenhum quadro chegou")
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.isRecording = false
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

            group.notify(queue: .main) {
                self.isBusy = false
                self.isRecording = false
                var okURLs: [URL] = []
                for t in writers {
                    if t.writer.status == .completed {
                        let bytes = (try? FileManager.default.attributesOfItem(atPath: t.url.path)[.size] as? Int) ?? 0
                        log("\(t.name): OK • \(t.appendedFrames) quadros • \(t.droppedFrames) perdidos • \(bytes / 1_000_000) MB")
                        okURLs.append(t.url)
                    } else {
                        log("\(t.name): FALHOU • status=\(t.writer.status.rawValue) • \(t.writer.error?.localizedDescription ?? "sem detalhe")")
                    }
                }
                self.saveToPhotos(okURLs)
            }
        }
    }

    private func saveToPhotos(_ urls: [URL]) {
        guard !urls.isEmpty else {
            flash("Falha ao gravar (veja os logs)")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                log("Sem permissão para salvar na galeria (os arquivos ficam no app Arquivos > DualCam)")
                DispatchQueue.main.async { self.flash("Salvo só no app Arquivos (sem acesso à galeria)") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for url in urls {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
            }) { success, error in
                if success {
                    log("Salvo na galeria: \(urls.map(\.lastPathComponent).joined(separator: ", "))")
                    DispatchQueue.main.async { self.flash("2 vídeos salvos na galeria ✓") }
                } else {
                    log("ERRO ao salvar na galeria: \(error?.localizedDescription ?? "?")")
                    DispatchQueue.main.async { self.flash("Erro ao salvar na galeria (veja os logs)") }
                }
            }
        }
    }

    private func flash(_ message: String) {
        statusMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if self.statusMessage == message { self.statusMessage = nil }
        }
    }

    // MARK: Processamento de quadros (dataQueue)

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        guard recordingActive,
              let vWriter = writerVertical,
              let hWriter = writerHorizontal,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if !writingStarted {
            guard vWriter.writer.startWriting(), hWriter.writer.startWriting() else {
                log("ERRO startWriting: \(vWriter.writer.error?.localizedDescription ?? "")\(hWriter.writer.error?.localizedDescription ?? "")")
                recordingActive = false
                DispatchQueue.main.async {
                    self.uiTimer?.invalidate()
                    self.isRecording = false
                    self.flash("Erro ao gravar (veja os logs)")
                }
                return
            }
            vWriter.writer.startSession(atSourceTime: pts)
            hWriter.writer.startSession(atSourceTime: pts)
            startTime = pts
            writingStarted = true
            log("Primeiro quadro: \(CVPixelBufferGetWidth(pixelBuffer))x\(CVPixelBufferGetHeight(pixelBuffer))")
        }

        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let layout = CropLayout(bufferSize: size)
        panLock.lock()
        let currentPan = panValue
        panLock.unlock()

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        render(image, crop: layout.verticalRect(), into: vWriter, at: pts)
        render(image, crop: layout.horizontalRect(pan: currentPan), into: hWriter, at: pts)

        let second = Int(CMTimeGetSeconds(CMTimeSubtract(pts, startTime)))
        if second % 10 == 0, second != lastLoggedSecond {
            lastLoggedSecond = second
            log("Gravando \(second)s • perdidos 9:16=\(vWriter.droppedFrames) 16:9=\(hWriter.droppedFrames) • temperatura=\(thermalText())")
        }
    }

    private func render(_ image: CIImage, crop r: CGRect, into track: TrackWriter, at pts: CMTime) {
        guard track.writer.status == .writing else { return }
        guard track.videoInput.isReadyForMoreMediaData else {
            track.droppedFrames += 1
            return
        }
        guard let pool = track.adaptor.pixelBufferPool else {
            track.droppedFrames += 1
            return
        }
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
        guard let output else {
            track.droppedFrames += 1
            return
        }

        // Core Image usa origem no canto inferior esquerdo: inverte o Y do recorte.
        let imageHeight = image.extent.height
        let ciRect = CGRect(x: r.minX, y: imageHeight - r.maxY, width: r.width, height: r.height)
        let sx = track.storedSize.width / ciRect.width
        let sy = track.storedSize.height / ciRect.height

        let cropped = image
            .cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        ciContext.render(cropped,
                         to: output,
                         bounds: CGRect(origin: .zero, size: track.storedSize),
                         colorSpace: outputColorSpace)

        if track.adaptor.append(output, withPresentationTime: pts) {
            track.appendedFrames += 1
        } else {
            track.droppedFrames += 1
            if track.droppedFrames % 30 == 1 {
                log("\(track.name): append falhou • \(track.writer.error?.localizedDescription ?? "sem detalhe")")
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard recordingActive, writingStarted else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard CMTimeCompare(pts, startTime) >= 0 else { return }
        for track in [writerVertical, writerHorizontal] {
            guard let track, track.writer.status == .writing,
                  let input = track.audioInput, input.isReadyForMoreMediaData else { continue }
            input.append(sampleBuffer)
        }
    }

    // MARK: Eventos do sistema

    private func observeSystemEvents() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            log("ERRO da sessão de câmera: \(error?.localizedDescription ?? "?")")
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { note in
            log("Câmera interrompida: \(String(describing: note.userInfo))")
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { _ in
            log("Interrupção da câmera terminou")
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            log("Temperatura do aparelho: \(self?.thermalText() ?? "?")")
        }
    }

    private func thermalText() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "morno"
        case .serious: return "QUENTE"
        case .critical: return "CRÍTICO"
        @unknown default: return "?"
        }
    }
}

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            handleVideo(sampleBuffer)
        } else if output === audioOutput {
            handleAudio(sampleBuffer)
        }
    }
}
