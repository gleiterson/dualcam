// Teste "não perder o take" (roda no Mac do build, antes do IPA).
// Grava com o TrackWriter do app, mata o processo no meio e confere se o TakeFiles do app recupera.
import AVFoundation
import Foundation

// O que o TrackWriter usa do resto do app.
enum CodecChoice { case hevc, h264 }
func log(_ message: String) { print("      \(message)") }

let size = CGSize(width: 1920, height: 1080)
let fps = 30

func makeWriter(_ url: URL) throws -> TrackWriter {
    try TrackWriter(name: "16:9", url: url, storedSize: size, codec: .h264, bitrate: 8_000_000, frameRate: fps,
                    transform: CGAffineTransform(rotationAngle: .pi / 2),
                    audioSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
}

/// Um bloco de som (tom de 440 Hz) com a duração de um quadro.
func tone(_ i: Int) -> CMSampleBuffer {
    let count = 48_000 / fps
    var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
        mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    let step: Double = 2 * Double.pi * 440 / 48_000
    let samples: [Int16] = (0..<count).map { (n: Int) -> Int16 in
        let angle: Double = step * Double(i * count + n)
        return Int16(8000 * sin(angle))
    }
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                       customBlockSource: nil, offsetToData: 0, dataLength: count * 2,
                                       flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    _ = samples.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2)
    }
    var out: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
        sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(i * count), timescale: 48_000),
        packetDescriptions: nil, sampleBufferOut: &out)
    return out!
}

/// Grava `seconds` no ritmo real (como a câmera). `progress`: arquivo onde anota o último quadro entregue.
func record(_ track: TrackWriter, seconds: Int, progress: URL? = nil) {
    let begin = Date()
    guard track.writer.startWriting() else { print("::error::startWriting: \(String(describing: track.writer.error))"); exit(1) }
    track.writer.startSession(atSourceTime: .zero)
    for i in 0..<(seconds * fps) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, track.adaptor.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        for plane in 0..<max(CVPixelBufferGetPlaneCount(buffer!), 1) {
            let planar = CVPixelBufferGetPlaneCount(buffer!) > 0
            let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer!, plane)! : CVPixelBufferGetBaseAddress(buffer!)!
            let bytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer!, plane) * CVPixelBufferGetHeightOfPlane(buffer!, plane)
                : CVPixelBufferGetDataSize(buffer!)
            memset(base, Int32(40 + i % 150), bytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        if track.videoInput.isReadyForMoreMediaData,
           track.adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) {
            track.appendedFrames += 1
        }
        if let audio = track.audioInput, audio.isReadyForMoreMediaData { audio.append(tone(i)) }
        if let progress { try? Data("\(i + 1)".utf8).write(to: progress) }
        Thread.sleep(until: begin.addingTimeInterval(Double(i + 1) / Double(fps)))
    }
}

let args = CommandLine.arguments
if args.count == 5, args[1] == "gravar" {          // processo que vai ser morto
    let track = try makeWriter(URL(fileURLWithPath: args[2]))
    if let seconds = Double(args[4]), seconds > 0 {  // outro tamanho de bloco, só para comparar
        track.writer.movieFragmentInterval = CMTime(seconds: seconds, preferredTimescale: 600)
    }
    record(track, seconds: 60, progress: URL(fileURLWithPath: args[3]))
    exit(0)
}

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String) {
    if !ok { failures += 1 }
    print("\(ok ? "OK   " : "FALHA") \(name): \(detail)")
}

func describe(_ url: URL) async throws -> (seconds: Double, video: Int, audio: Int, transform: CGAffineTransform, frames: Int) {
    let asset = AVURLAsset(url: url)
    let video = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    let seconds = CMTimeGetSeconds(try await asset.load(.duration))
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: video[0], outputSettings: nil)
    reader.add(output)
    reader.startReading()
    var frames = 0
    while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
    return (seconds, video.count, audio.count, try await video[0].load(.preferredTransform), frames)
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("flowtake-teste", isDirectory: true)
try? FileManager.default.removeItem(at: root)
let work = root.appendingPathComponent("EmGravacao"), final = root.appendingPathComponent("Gravacoes")
for f in [work, final] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }

// 1. Gravação normal de 5 s: MP4 no fim, mesma quantidade de quadros, com som e rotação.
let normal = work.appendingPathComponent("FlowTake_20260101_100000_horizontal_16x9.mov")
let track = try makeWriter(normal)
record(track, seconds: 5)
track.writer.endSession(atSourceTime: CMTime(value: CMTimeValue(5 * fps), timescale: CMTimeScale(fps)))
track.videoInput.markAsFinished()
track.audioInput?.markAsFinished()
await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in track.writer.finishWriting { c.resume() } }
if let url = await TakeFiles.deliver(normal, to: final, as: .mp4) {
    let d = try await describe(url)
    check("take normal", url.pathExtension == "mp4" && abs(d.seconds - 5) < 0.1 && d.frames == track.appendedFrames
            && d.audio == 1 && abs(d.transform.b - 1) < 0.01 && !FileManager.default.fileExists(atPath: normal.path),
          "\(url.pathExtension) • \(String(format: "%.2f", d.seconds)) s • \(d.frames)/\(track.appendedFrames) quadros • \(d.audio) trilha de som")
} else { check("take normal", false, "não entregou") }

// A cor fica marcada no arquivo final.
let colors = try await AVURLAsset(url: final.appendingPathComponent("FlowTake_20260101_100000_horizontal_16x9.mp4"))
    .loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
let matrix = CMFormatDescriptionGetExtension(colors, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String
check("cor marcada", matrix == kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String, matrix ?? "sem marca")

// 2. App morto depois de ~9 s gravados: mede quanto se perdeu do fim, em MP4 e em MOV.
// As linhas "compara" só informam (outros tamanhos de bloco).
for (index, (type, ext, block)) in [(AVFileType.mp4, "mp4", 0.0), (.mov, "mov", 0), (.mp4, "mp4", 2), (.mp4, "mp4", 1), (.mp4, "mp4", 0.5)].enumerated() {
    let raw = work.appendingPathComponent("FlowTake_20260101_11000\(index)_horizontal_16x9.mov")
    let progress = root.appendingPathComponent("quadros\(index).txt")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: args[0])
    child.arguments = ["gravar", raw.path, progress.path, "\(block)"]
    try child.run()
    func recorded() -> Int { (try? String(contentsOf: progress, encoding: .utf8)).flatMap { Int($0) } ?? 0 }
    let limit = Date().addingTimeInterval(40)
    while recorded() < 285, Date() < limit { try await Task.sleep(nanoseconds: 20_000_000) }     // 9,5 s
    kill(child.processIdentifier, SIGKILL)
    child.waitUntilExit()
    let given = Double(recorded()) / Double(fps)
    guard await TakeFiles.isPlayable(raw), let url = await TakeFiles.deliver(raw, to: final, as: type, rewrite: true) else {
        check("app morto (\(ext))", false, "não abriu"); continue
    }
    let d = try await describe(url)
    let detail = String(format: "gravados %.1f s, recuperados %.1f s, perdidos %.1f s", given, d.seconds, given - d.seconds)
        + " • \(d.frames) quadros • \(d.audio) trilha de som"
    if block > 0 { print("      compara bloco de \(block) s: \(detail)"); continue }
    check("app morto (\(ext))", url.pathExtension == ext && given >= 9 && given - d.seconds <= 3
            && abs(Double(d.frames) / Double(fps) - d.seconds) < 0.5 && d.audio == 1, detail)
}

// 3. Arquivo estragado não é dado como bom, mas também não some.
let broken = work.appendingPathComponent("FlowTake_20260101_120000_vertical_9x16.mov")
try Data(repeating: 7, count: 100_000).write(to: broken)
let playable = await TakeFiles.isPlayable(broken)
let moved = TakeFiles.move(broken, to: final)
check("arquivo estragado", !playable && moved != nil && FileManager.default.fileExists(atPath: moved!.path), "guardado sem apagar")

try? FileManager.default.removeItem(at: root)
print(failures == 0 ? "Gravação: OK" : "::error::Gravação: \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
