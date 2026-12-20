import AVFoundation
import Vision
import UIKit

/// One detected person. Joint positions are normalized (0...1) in the camera
/// image as Vision sees it: upright, not mirrored, origin at the top left.
struct BodyPose: Identifiable {
    var id: Int
    let joints: [VNHumanBodyPoseObservation.JointName: CGPoint]

    var centerX: CGFloat {
        guard !joints.isEmpty else { return 0 }
        return joints.values.map(\.x).reduce(0, +) / CGFloat(joints.count)
    }

    /// Head and at least one ankle are visible.
    var isFullBody: Bool {
        (joints[.nose] != nil || joints[.neck] != nil)
            && (joints[.leftAnkle] != nil || joints[.rightAnkle] != nil)
    }
}

struct LogEvent: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

/// Poses change every frame, so they live in their own object: only the
/// skeleton overlay redraws at camera rate, not the whole screen.
final class PoseStore: ObservableObject {
    @Published var poses: [BodyPose] = []
    @Published var imageSize = CGSize(width: 16, height: 9)
}

struct SpikeError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Runs the front camera, detects body poses with Vision on every frame, and
/// measures frame rate, Vision time, camera interruptions and stalls.
final class CameraModel: NSObject, ObservableObject {
    enum Status: Equatable {
        case starting
        case running
        case interrupted(String)
        case denied
        case failed(String)
    }

    // Shown in the UI; updated on the main thread.
    @Published private(set) var status: Status = .starting
    @Published private(set) var cameraFPS: Double = 0
    @Published private(set) var trackingFPS: Double = 0
    @Published private(set) var visionMilliseconds: Double = 0
    @Published private(set) var bodyCount = 0
    @Published private(set) var fullBodyVisible = false
    @Published private(set) var formatText = "–"
    @Published private(set) var multitaskingSupported = false
    @Published private(set) var multitaskingEnabled = false
    @Published private(set) var events: [LogEvent] = []
    @Published var prefers60FPS = true {
        didSet {
            guard oldValue != prefers60FPS else { return }
            let target = prefers60FPS ? 60.0 : 30.0
            sessionQueue.async { self.applyFrameRate(target: target) }
        }
    }

    let poseStore = PoseStore()
    let session: AVCaptureSession
    let previewLayer: AVCaptureVideoPreviewLayer

    private let sessionQueue = DispatchQueue(label: "MoveTracker.session")
    private let videoQueue = DispatchQueue(label: "MoveTracker.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()

    // Session queue only.
    private var device: AVCaptureDevice?
    private var configured = false
    private var notificationTokens: [NSObjectProtocol] = []
    private var stallTimer: DispatchSourceTimer?
    private var stallReported = false
    private var pressureObservation: NSKeyValueObservation?

    // Main thread only.
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []

    // Video queue only.
    private var windowStart = CACurrentMediaTime()
    private var windowDelivered = 0
    private var windowDropped = 0
    private var windowVisionTime = 0.0
    private var totalDelivered = 0
    private var totalDropped = 0
    private var totalVisionTime = 0.0
    private var totalFramesWithBody = 0
    private var totalFramesWithTwoBodies = 0
    private var statsStart: CFTimeInterval?
    private var lowFPSSince: CFTimeInterval?
    private var lowFPSReported = false
    private var visionErrorReported = false

    // Written on the video queue, read by the stall timer on the session queue.
    private let frameLock = NSLock()
    private var _lastFrameTime: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval {
        get { frameLock.lock(); defer { frameLock.unlock() }; return _lastFrameTime }
        set { frameLock.lock(); _lastFrameTime = newValue; frameLock.unlock() }
    }

    override init() {
        let session = AVCaptureSession()
        self.session = session
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        self.previewLayer = layer
        super.init()
    }

    // MARK: - Starting

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { self.configureAndRun() }
                } else {
                    self.setStatus(.denied)
                }
            }
        default:
            setStatus(.denied)
        }
    }

    private func configureAndRun() {
        if !configured {
            do {
                try configure()
            } catch {
                setStatus(.failed(error.localizedDescription))
                log("Setup failed: \(error.localizedDescription)")
                return
            }
        }
        if !session.isRunning {
            session.startRunning()
        }
    }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            throw SpikeError("No front camera found.")
        }
        self.device = device

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw SpikeError("Can't add the camera input.") }
        session.addInput(input)

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(videoOutput) else { throw SpikeError("Can't add the video output.") }
        session.addOutput(videoOutput)

        // Vision gets the unmirrored image; the overlay mirrors the points to
        // match the mirrored front-camera preview.
        if let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }

        applyFrameRate(target: 60)

        configured = true
        let supported = session.isMultitaskingCameraAccessSupported
        log("Device: \(Self.deviceModel()), iPadOS/iOS \(UIDevice.current.systemVersion)")
        log("Camera: \(device.localizedName). Multitasking camera access supported: \(supported ? "yes" : "no")")

        addNotificationObservers()
        observeSystemPressure(device: device)
        startStallTimer()

        DispatchQueue.main.async {
            self.multitaskingSupported = supported
            self.setUpRotation(device: device)
        }
    }

    /// Picks a format near 1280x720 that reaches the target frame rate.
    /// Session queue only.
    private func applyFrameRate(target: Double) {
        guard let device else { return }

        func maxRate(_ format: AVCaptureDevice.Format) -> Double {
            format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        }
        func width(_ format: AVCaptureDevice.Format) -> Int32 {
            CMVideoFormatDescriptionGetDimensions(format.formatDescription).width
        }

        let candidates = device.formats.filter { format in
            let w = width(format)
            return w >= 640 && w <= 1920
                && maxRate(format) >= target - 0.5
                && CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        let format = candidates.min { abs(width($0) - 1280) < abs(width($1) - 1280) } ?? device.activeFormat

        guard let range = format.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) else { return }
        let duration: CMTime
        if target >= range.maxFrameRate - 0.5 {
            duration = range.minFrameDuration
        } else if target >= range.minFrameRate {
            duration = CMTime(value: 1, timescale: CMTimeScale(target))
        } else {
            duration = range.maxFrameDuration
        }

        do {
            try device.lockForConfiguration()
            if device.activeFormat != format {
                device.activeFormat = format
            }
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            log("Couldn't set the frame rate: \(error.localizedDescription)")
            return
        }

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let fps = Int((1.0 / duration.seconds).rounded())
        let text = "\(dims.width)×\(dims.height) @ \(fps) fps"
        log("Camera format: \(text)")
        DispatchQueue.main.async { self.formatText = text }
    }

    /// Keeps the preview and the frames Vision sees upright as the iPad rotates.
    /// Main thread only.
    private func setUpRotation(device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator

        rotationObservations.append(
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = self?.previewLayer.connection,
                          connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            }
        )
        rotationObservations.append(
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                self?.sessionQueue.async {
                    guard let self,
                          let connection = self.videoOutput.connection(with: .video),
                          connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            }
        )
    }

    // MARK: - Remote-play camera check

    /// Asks to keep the camera running while another app (such as FaceTime)
    /// shares the screen or runs in Picture in Picture.
    func setMultitaskingCameraAccess(_ enabled: Bool) {
        sessionQueue.async {
            guard self.session.isMultitaskingCameraAccessSupported else {
                self.log("Multitasking camera access is not supported on this device.")
                return
            }
            self.session.beginConfiguration()
            self.session.isMultitaskingCameraAccessEnabled = enabled
            self.session.commitConfiguration()
            let now = self.session.isMultitaskingCameraAccessEnabled
            self.log("Multitasking camera access requested \(enabled ? "on" : "off"), now \(now ? "on" : "off").")
            DispatchQueue.main.async { self.multitaskingEnabled = now }
        }
    }

    private func addNotificationObservers() {
        let center = NotificationCenter.default

        notificationTokens.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
            var reason = "unknown reason"
            if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
               let value = AVCaptureSession.InterruptionReason(rawValue: raw) {
                reason = Self.describe(value)
            }
            self?.log("Camera interrupted: \(reason)")
            self?.status = .interrupted(reason)
        })

        notificationTokens.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
            self?.log("Camera interruption ended")
            self?.status = .running
        })

        notificationTokens.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            self?.log("Camera error: \(error?.localizedDescription ?? "unknown"). Restarting.")
            self?.sessionQueue.async {
                guard let self, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        })

        notificationTokens.append(center.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: .main) { [weak self] _ in
            self?.log("Camera started")
            self?.status = .running
        })

        notificationTokens.append(center.addObserver(forName: AVCaptureSession.didStopRunningNotification, object: session, queue: .main) { [weak self] _ in
            self?.log("Camera stopped")
        })
    }

    private func observeSystemPressure(device: AVCaptureDevice) {
        pressureObservation = device.observe(\.systemPressureState, options: [.new]) { [weak self] device, _ in
            let level = device.systemPressureState.level
            self?.log("System pressure (heat or power): \(level.rawValue)")
        }
    }

    /// Logs when frames stop arriving for more than half a second, which is
    /// what happens when another app takes the camera.
    private func startStallTimer() {
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + 1, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let last = self.lastFrameTime
            guard last > 0 else { return }
            let gap = CACurrentMediaTime() - last
            if gap > 0.5, !self.stallReported {
                self.stallReported = true
                self.log("No camera frames for over 0.5 s")
            } else if gap <= 0.5, self.stallReported {
                self.stallReported = false
                self.log("Camera frames resumed")
            }
        }
        timer.resume()
        stallTimer = timer
    }

    // MARK: - Logging and report

    func log(_ text: String) {
        let event = LogEvent(date: Date(), text: text)
        print("[MoveTracker] \(text)")
        DispatchQueue.main.async {
            self.events.append(event)
            if self.events.count > 500 {
                self.events.removeFirst(self.events.count - 500)
            }
        }
    }

    /// A plain-text summary plus the event log, to paste into a message.
    func makeReport(completion: @escaping (String) -> Void) {
        videoQueue.async {
            let seconds = self.statsStart.map { CACurrentMediaTime() - $0 } ?? 0
            let frames = max(self.totalDelivered, 1)
            let summary = [
                "MoveTracker report",
                "Device: \(Self.deviceModel()), iPadOS/iOS \(UIDevice.current.systemVersion)",
                String(format: "Run time: %.0f s", seconds),
                String(format: "Average camera rate: %.1f fps", seconds > 0 ? Double(self.totalDelivered + self.totalDropped) / seconds : 0),
                String(format: "Average tracking rate: %.1f fps", seconds > 0 ? Double(self.totalDelivered) / seconds : 0),
                String(format: "Average Vision time: %.1f ms per frame", self.totalVisionTime / Double(frames) * 1000),
                String(format: "Frames with a body: %.0f%%", Double(self.totalFramesWithBody) / Double(frames) * 100),
                String(format: "Frames with two or more bodies: %.0f%%", Double(self.totalFramesWithTwoBodies) / Double(frames) * 100),
                "Frames dropped: \(self.totalDropped)"
            ].joined(separator: "\n")
            DispatchQueue.main.async {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm:ss"
                let lines = self.events.map { "\(formatter.string(from: $0.date))  \($0.text)" }
                completion(summary + "\n\nEvents:\n" + lines.joined(separator: "\n"))
            }
        }
    }

    private func setStatus(_ status: Status) {
        DispatchQueue.main.async { self.status = status }
    }

    static func describe(_ reason: AVCaptureSession.InterruptionReason) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground:
            return "app went to the background"
        case .audioDeviceInUseByAnotherClient:
            return "microphone in use by another app"
        case .videoDeviceInUseByAnotherClient:
            return "camera in use by another app"
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            return "camera not available with several apps on screen"
        case .videoDeviceNotAvailableDueToSystemPressure:
            return "camera stopped because of heat or power"
        @unknown default:
            return "other reason (\(reason.rawValue))"
        }
    }

    static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let identifier = withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
    }
}

// MARK: - Frames

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let frameTime = CACurrentMediaTime()
        lastFrameTime = frameTime
        if statsStart == nil {
            statsStart = frameTime
            windowStart = frameTime
        }

        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))

        // The output connection is rotated so frames arrive upright.
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var poses: [BodyPose] = []
        do {
            try handler.perform([bodyRequest])
            poses = (bodyRequest.results ?? [])
                .compactMap(Self.makePose)
                .sorted { $0.centerX < $1.centerX }
            for index in poses.indices { poses[index].id = index }
        } catch {
            if !visionErrorReported {
                visionErrorReported = true
                log("Vision error: \(error.localizedDescription)")
            }
        }
        let visionTime = CACurrentMediaTime() - frameTime

        updateStats(now: frameTime, visionTime: visionTime, poses: poses)

        let store = poseStore
        DispatchQueue.main.async {
            if store.imageSize != size { store.imageSize = size }
            store.poses = poses
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lastFrameTime = CACurrentMediaTime()
        windowDropped += 1
        totalDropped += 1
    }

    private static func makePose(_ observation: VNHumanBodyPoseObservation) -> BodyPose? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        var joints: [VNHumanBodyPoseObservation.JointName: CGPoint] = [:]
        for (name, point) in points where point.confidence > 0.3 {
            // Vision's origin is bottom left; flip to top left.
            joints[name] = CGPoint(x: point.location.x, y: 1 - point.location.y)
        }
        return joints.count >= 4 ? BodyPose(id: 0, joints: joints) : nil
    }

    /// Video queue only.
    private func updateStats(now: CFTimeInterval, visionTime: Double, poses: [BodyPose]) {
        windowDelivered += 1
        totalDelivered += 1
        windowVisionTime += visionTime
        totalVisionTime += visionTime
        if !poses.isEmpty { totalFramesWithBody += 1 }
        if poses.count >= 2 { totalFramesWithTwoBodies += 1 }

        let elapsed = now - windowStart
        guard elapsed >= 0.5 else { return }

        let cameraFPS = Double(windowDelivered + windowDropped) / elapsed
        let trackingFPS = Double(windowDelivered) / elapsed
        let milliseconds = windowVisionTime / Double(windowDelivered) * 1000
        windowStart = now
        windowDelivered = 0
        windowDropped = 0
        windowVisionTime = 0

        if trackingFPS < 20 {
            if let since = lowFPSSince {
                if now - since > 1, !lowFPSReported {
                    lowFPSReported = true
                    log(String(format: "Tracking slowed to %.0f fps", trackingFPS))
                }
            } else {
                lowFPSSince = now
            }
        } else {
            if lowFPSReported {
                log(String(format: "Tracking back to %.0f fps", trackingFPS))
            }
            lowFPSSince = nil
            lowFPSReported = false
        }

        let count = poses.count
        let fullBody = poses.contains { $0.isFullBody }
        DispatchQueue.main.async {
            self.cameraFPS = cameraFPS
            self.trackingFPS = trackingFPS
            self.visionMilliseconds = milliseconds
            self.bodyCount = count
            self.fullBodyVisible = fullBody
        }
    }
}
