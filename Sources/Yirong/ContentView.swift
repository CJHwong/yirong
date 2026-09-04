import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import FaceSwapKit

struct ContentView: View {
    @StateObject private var engine = SwapEngine()
    @State private var camera = CameraController()
    @State private var devices: [AVCaptureDevice] = []
    @State private var selectedDeviceID: String = ""
    @State private var cameraError: String?

    var body: some View {
        VStack(spacing: 0) {
            preview
            controls
        }
        .frame(minWidth: 900, minHeight: 640)
        .onAppear(perform: start)
    }

    private var preview: some View {
        ZStack {
            Color.black
            if let image = engine.previewImage {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(cameraError ?? "Waiting for camera…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("Camera", selection: $selectedDeviceID) {
                    ForEach(devices, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
                .frame(maxWidth: 320)
                .onChange(of: selectedDeviceID) { _, id in startCapture(deviceID: id) }

                Picker("Model", selection: $engine.modelID) {
                    ForEach(SwapModelSpec.all) { spec in
                        Text(spec.displayName).tag(spec.id)
                    }
                }
                .frame(maxWidth: 190)

                Button("Choose source face…", action: chooseSource)

                Toggle("Swap", isOn: $engine.swapEnabled)
                    .toggleStyle(.switch)
                    .disabled(!engine.sourceLoaded)

                Toggle("All faces", isOn: $engine.allFaces)
                    .toggleStyle(.switch)
                    .disabled(!engine.sourceLoaded)

                Toggle("Fast detect", isOn: $engine.fastDetect)
                    .toggleStyle(.switch)
                    .help("Detect on one frame in three. Faster, but the swap trails quick movement.")

                Spacer()

                HStack(spacing: 6) {
                    Text("Sharpen")
                    Slider(value: $engine.sharpness, in: 0...1.5)
                        .frame(width: 90)
                    Text(String(format: "%.1f", engine.sharpness))
                        .monospacedDigit()
                        .frame(width: 24, alignment: .trailing)
                }
                .font(.caption)

                Text(String(format: "%.1f fps", engine.framesPerSecond))
                    .monospacedDigit()
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(engine.framesPerSecond >= 10 ? Color.green : Color.orange)
            }

            HStack {
                Text(cameraError ?? engine.status)
                    .font(.caption)
                    .foregroundStyle(cameraError == nil ? Color.secondary : Color.red)
                    .lineLimit(1)
                Spacer()
            }
        }
        .padding(12)
        .background(.bar)
    }

    private func start() {
        engine.loadModels(from: ModelLocator.directory)
        if let model = ProcessInfo.processInfo.environment["YR_MODEL"],
           SwapModelSpec.all.contains(where: { $0.id == model }) {
            engine.modelID = model
        }
        if let preset = ProcessInfo.processInfo.environment["YR_SOURCE"] {
            engine.setSource(url: URL(fileURLWithPath: preset))
        }
        // Both run on the capture queue: the guard keeps discarded frames from
        // costing a copy, and processing hands straight to the pipeline queue
        // without a main-actor round trip.
        camera.shouldProcess = { engine.beginFrameIfIdle() }
        camera.onFrame = { frame in engine.process(frame: frame) }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in
                guard granted else {
                    cameraError = "Camera access denied. Grant it in System Settings > Privacy & Security > Camera."
                    return
                }
                devices = CameraController.availableCameras()
                guard let first = devices.first else {
                    cameraError = "No camera found."
                    return
                }
                selectedDeviceID = first.uniqueID
                startCapture(deviceID: first.uniqueID)
            }
        }
    }

    private func startCapture(deviceID: String) {
        guard let device = devices.first(where: { $0.uniqueID == deviceID }) else { return }
        do {
            cameraError = nil
            try camera.start(device: device)
        } catch {
            cameraError = "\(error.localizedDescription)"
        }
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Pick a photo of the face to wear"
        if panel.runModal() == .OK, let url = panel.url {
            engine.setSource(url: url)
        }
    }
}

/// Models live in the bundle when packaged and in the source tree during
/// development, so both are checked.
enum ModelLocator {
    static var directory: URL {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models"),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("emap.bin").path) {
            return bundled
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Models")
    }
}
