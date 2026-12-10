import SwiftUI

struct ContentView: View {
    @StateObject private var engine = CameraEngine()
    @State private var showLog = false

    private var layout: CropLayout { CropLayout(bufferSize: engine.bufferSize) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                previewArea
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 8)

            if let message = engine.statusMessage {
                VStack {
                    Text(message)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 50)
                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: engine.statusMessage)
        .task { await engine.start() }
        .sheet(isPresented: $showLog) { LogView() }
    }

    // MARK: Partes da tela

    private var topBar: some View {
        HStack {
            if engine.isRecording {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text(timeText(engine.elapsed))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
            } else {
                Text("DualCam")
                    .font(.headline)
            }
            Spacer()
            Text("\(engine.sensorMode.rawValue) · \(engine.codec.rawValue) · 1080p30")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private var previewArea: some View {
        CameraPreview(session: engine.session)
            .aspectRatio(layout.displayAspect, contentMode: .fit)
            .overlay {
                FrameOverlay(layout: layout, pan: $engine.pan) { point in
                    engine.focus(at: point)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                showLog = true
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title2)
                    .frame(width: 60, height: 60)
            }

            Spacer()

            RecordButton(isRecording: engine.isRecording) {
                if engine.isRecording {
                    engine.stopRecording()
                } else {
                    engine.startRecording()
                }
            }
            .disabled(engine.isBusy)

            Spacer()

            settingsMenu
                .frame(width: 60, height: 60)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var settingsMenu: some View {
        Menu {
            Picker("Sensor", selection: Binding(
                get: { engine.sensorMode },
                set: { engine.setSensorMode($0) }
            )) {
                ForEach(SensorMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            Picker("Codec", selection: $engine.codec) {
                ForEach(CodecChoice.allCases) { codec in
                    Text(codec.rawValue).tag(codec)
                }
            }
            Button("Centralizar o 16:9") {
                engine.pan = 0.5
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.title2)
        }
        .disabled(engine.isRecording)
    }

    private func timeText(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(.white, lineWidth: 4)
                    .frame(width: 78, height: 78)
                RoundedRectangle(cornerRadius: isRecording ? 6 : 32)
                    .fill(.red)
                    .frame(width: isRecording ? 30 : 64, height: isRecording ? 30 : 64)
            }
            .animation(.easeInOut(duration: 0.2), value: isRecording)
        }
        .buttonStyle(.plain)
    }
}
