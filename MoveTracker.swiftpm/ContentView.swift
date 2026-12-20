import SwiftUI
import AVFoundation
import Vision

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLog = false
    @State private var copied = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(previewLayer: camera.previewLayer)
                .ignoresSafeArea()
            SkeletonOverlay(store: camera.poseStore)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                HStack(alignment: .top) {
                    StatsPanel(camera: camera)
                    Spacer()
                    controls
                }
                statusBanner
                Spacer()
                if showLog {
                    EventLogView(events: camera.events)
                }
                hint
            }
            .padding()
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: camera.log("App is active")
            case .inactive: camera.log("App is inactive")
            case .background: camera.log("App is in the background")
            @unknown default: break
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .trailing, spacing: 10) {
            Toggle("60 fps camera", isOn: $camera.prefers60FPS)
            Toggle("Multitasking camera", isOn: Binding(
                get: { camera.multitaskingEnabled },
                set: { camera.setMultitaskingCameraAccess($0) }
            ))
            .disabled(!camera.multitaskingSupported)
            HStack {
                Button(showLog ? "Hide log" : "Show log") { showLog.toggle() }
                Button(copied ? "Copied" : "Copy report") {
                    camera.makeReport { text in
                        UIPasteboard.general.string = text
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .font(.callout)
        .frame(width: 260)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch camera.status {
        case .denied:
            Banner(text: "Camera access is off. Turn it on in Settings > Privacy & Security > Camera.")
        case .failed(let message):
            Banner(text: "Camera failed: \(message)")
        case .interrupted(let reason):
            Banner(text: "Camera paused: \(reason)")
        case .starting, .running:
            EmptyView()
        }
    }

    @ViewBuilder
    private var hint: some View {
        if camera.status == .running {
            if camera.bodyCount == 0 {
                Banner(text: "Stand about 6 to 8 feet back so your whole body is in view.")
            } else if !camera.fullBodyVisible {
                Banner(text: "Step back until your feet are in view.")
            }
        }
    }
}

private struct Banner: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct StatsPanel: View {
    @ObservedObject var camera: CameraModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Camera", String(format: "%.0f fps", camera.cameraFPS))
            row("Tracking", String(format: "%.0f fps", camera.trackingFPS), good: camera.trackingFPS >= 24)
            row("Vision", String(format: "%.1f ms", camera.visionMilliseconds))
            row("Bodies", "\(camera.bodyCount)")
            row("Full body", camera.fullBodyVisible ? "yes" : "no", good: camera.fullBodyVisible)
            row("Format", camera.formatText)
            row("Multitask cam", camera.multitaskingSupported ? (camera.multitaskingEnabled ? "on" : "off") : "unsupported")
        }
        .font(.system(.callout, design: .monospaced))
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ label: String, _ value: String, good: Bool? = nil) -> some View {
        HStack {
            Text(label)
                .frame(width: 130, alignment: .leading)
            Text(value)
                .foregroundStyle(good.map { $0 ? Color.green : Color.orange } ?? Color.primary)
        }
    }
}

private struct EventLogView: View {
    let events: [LogEvent]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(events.suffix(100)) { event in
                        HStack(alignment: .top) {
                            Text(event.date, format: .dateTime.hour().minute().second())
                                .foregroundStyle(.secondary)
                            Text(event.text)
                        }
                        .id(event.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: events.count) { _, _ in
                if let last = events.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
        .font(.system(.caption, design: .monospaced))
        .frame(maxHeight: 220)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Camera preview

struct CameraPreview: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.hostedLayer = previewLayer
        view.layer.addSublayer(previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {}
}

final class PreviewHostView: UIView {
    var hostedLayer: CALayer?

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostedLayer?.frame = bounds
        CATransaction.commit()
    }
}

// MARK: - Skeleton

struct SkeletonOverlay: View {
    @ObservedObject var store: PoseStore

    private static let bones: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        (.nose, .neck),
        (.nose, .leftEye), (.leftEye, .leftEar),
        (.nose, .rightEye), (.rightEye, .rightEar),
        (.neck, .leftShoulder), (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.neck, .rightShoulder), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.neck, .root),
        (.root, .leftHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.root, .rightHip), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
    ]

    private static let colors: [Color] = [.orange, .cyan, .pink, .yellow]

    var body: some View {
        Canvas { context, size in
            let mapper = PointMapper(imageSize: store.imageSize, viewSize: size)
            for pose in store.poses {
                let color = Self.colors[pose.id % Self.colors.count]
                var path = Path()
                for (a, b) in Self.bones {
                    guard let pa = pose.joints[a], let pb = pose.joints[b] else { continue }
                    path.move(to: mapper.map(pa))
                    path.addLine(to: mapper.map(pb))
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                for point in pose.joints.values {
                    let center = mapper.map(point)
                    context.fill(Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)), with: .color(.white))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Maps a normalized point in the camera image to the screen, matching the
/// preview layer: aspect fill, and mirrored like the front camera preview.
struct PointMapper {
    let imageSize: CGSize
    let viewSize: CGSize

    func map(_ point: CGPoint) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let drawnWidth = imageSize.width * scale
        let drawnHeight = imageSize.height * scale
        let offsetX = (viewSize.width - drawnWidth) / 2
        let offsetY = (viewSize.height - drawnHeight) / 2
        return CGPoint(x: offsetX + (1 - point.x) * drawnWidth,
                       y: offsetY + point.y * drawnHeight)
    }
}
