import AVFoundation
import Foundation
import Synchronization

@MainActor
final class DeviceCamera: CameraSource {
    let previewLayer: AVCaptureVideoPreviewLayer?
    private let worker: CameraWorker
    private var run: CameraRun?

    init() {
        let session = AVCaptureSession()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        previewLayer = preview
        worker = CameraWorker(session: session)
    }

    func start(_ handler: @escaping CameraEventHandler) {
        stop()
        let current = CameraRun(handler)
        run = current
        worker.start(current)
    }

    func update(_ viewfinder: Viewfinder) {
        worker.update(viewfinder)
    }

    func shutter() {
        worker.shutter()
    }

    func stop() {
        guard let run else { return }
        run.cancel()
        self.run = nil
        worker.stop()
    }
}

/// Configuration, capture state and sample callbacks are confined to one serial queue.
/// KVO only increments a locked revision. Notifications invalidate the thread-safe run.
/// The preview receives its session once, on the main actor, before the worker starts.
/// Photo callbacks return only Sendable values to the queue. No sample or photo crosses it.
private final class CameraWorker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "au.com.leew.bowerkeep.camera", qos: .userInitiated)
    private let session: AVCaptureSession
    private let photos = AVCapturePhotoOutput()
    private let video = AVCaptureVideoDataOutput()
    private var camera: AVCaptureDevice?
    private var readers: [Int64: PhotoReader] = [:]
    private var current: CameraRun?
    private var readiness = CameraReadiness()
    private let adjustments = Mutex<UInt64>(0)
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var gate = CaptureGate()
    private var nextFrame = ContinuousClock.now

    init(session: AVCaptureSession) {
        self.session = session
    }

    func start(_ run: CameraRun) {
        queue.async { [self] in
            guard !run.cancelled else { return }
            if camera == nil, !configure() {
                run.send(.unavailable)
                return
            }
            guard !run.cancelled else { return }
            current = run
            observeInterruptions(for: run)
            session.startRunning()
            guard session.isRunning else {
                run.cancel(interrupted: true)
                return
            }
            readiness.started()
            if readiness.canCapture { run.send(.ready) }
        }
    }

    func update(_ layout: Viewfinder) {
        queue.async { [self] in
            guard readiness.viewfinder != layout else { return }
            markAdjustment()
            readiness.update(layout)
            if readiness.canCapture { current?.send(.ready) }
        }
    }

    func shutter() {
        queue.async { [self] in
            guard let current, !current.cancelled else { return }
            guard readiness.canCapture, let viewfinder = readiness.viewfinder else {
                current.send(.unreadable)
                return
            }
            guard gate.manual() else { return }
            capture(current, viewfinder: viewfinder)
        }
    }

    func stop() {
        queue.async { [self] in
            current = nil
            gate.suspend()
            readiness.stop()
            notifications.forEach { NotificationCenter.default.removeObserver($0) }
            notifications.removeAll()
            if session.isRunning { session.stopRunning() }
        }
    }

    private func observeInterruptions(for run: CameraRun) {
        let names = [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification]
        notifications = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { _ in
                run.cancel(interrupted: true)
            }
        }
    }

    private func markAdjustment() {
        adjustments.withLock { $0 &+= 1 }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer {
            if camera == nil {
                session.outputs.forEach { session.removeOutput($0) }
                session.inputs.forEach { session.removeInput($0) }
            }
            session.commitConfiguration()
        }
        guard session.canSetSessionPreset(.photo), session.canAddInput(input) else { return false }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(photos) else { return false }
        session.addOutput(photos)
        photos.maxPhotoQualityPrioritization = .quality
        guard session.canAddOutput(video) else { return false }
        video.alwaysDiscardsLateVideoFrames = true
        session.addOutput(video)
        for output: AVCaptureOutput in [video, photos] {
            guard let connection = output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(90) else { return false }
            connection.videoRotationAngle = 90
        }
        video.setSampleBufferDelegate(self, queue: queue)
        // Focus or exposure can change between two sampled frames, even during a Vision call.
        observations = [
            device.observe(\.isAdjustingFocus) { [weak self] _, _ in self?.markAdjustment() },
            device.observe(\.isAdjustingExposure) { [weak self] _, _ in self?.markAdjustment() }
        ]
        camera = device
        return true
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let current, !current.cancelled, !gate.isCapturing, let camera, readiness.canCapture,
              let viewfinder = readiness.viewfinder else { return }
        let focused = !camera.isAdjustingFocus
        let exposed = !camera.isAdjustingExposure
        if !focused || !exposed { markAdjustment() }
        guard ContinuousClock.now >= nextFrame,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        nextFrame = .now + .milliseconds(120)
        let revision = adjustments.withLock { $0 }
        let reading = autoreleasepool { try? CameraOCR.live(pixels, viewfinder: viewfinder, run: current) }
            ?? CameraText(title: [], footer: [])
        guard !current.cancelled else { return }
        let unchanged = adjustments.withLock { $0 == revision }
        let focusStable = unchanged && focused && !camera.isAdjustingFocus
        let exposureStable = exposed && !camera.isAdjustingExposure
        current.send(.live(reading, stable: focusStable && exposureStable))
        if gate.observe(
            reading.singleTitle?.text ?? "", focusStable: focusStable,
            exposureStable: exposureStable, revision: revision
        ) {
            capture(current, viewfinder: viewfinder)
        }
    }

    private func capture(_ run: CameraRun, viewfinder: Viewfinder) {
        guard !run.cancelled, session.isRunning, photos.connection(with: .video)?.isActive == true else {
            gate.suspend()
            run.send(.unavailable)
            return
        }
        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = .quality
        let id = settings.uniqueID
        let receiver = PhotoReader(viewfinder: viewfinder, run: run) { [weak self] result in
            self?.finish(id, run: run, result: result)
        }
        readers[id] = receiver
        run.send(.capturing)
        photos.capturePhoto(with: settings, delegate: receiver)
    }

    private func finish(_ id: Int64, run: CameraRun, result: CameraText?) {
        queue.async { [self] in
            guard readers.removeValue(forKey: id) != nil, current === run, !run.cancelled else { return }
            let event: CameraEvent
            if let result, !result.title.isEmpty || !result.footer.isEmpty {
                event = .recognized(result)
            } else {
                event = .unreadable
            }
            // A sheet can interrupt a later capture between OCR and main-actor delivery.
            // Keep the gate closed until that delivery, or release it through suspend().
            let title = result?.singleTitle?.text
            run.send(event) { [self] in
                queue.async { [self] in
                    guard current === run else { return }
                    gate.finish(title: title)
                }
            }
        }
    }
}
