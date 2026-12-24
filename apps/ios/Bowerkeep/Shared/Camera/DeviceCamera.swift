import AVFoundation
import Foundation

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

/// All mutable state, configuration and sample callbacks are confined to one serial queue.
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
    private var viewfinder: Viewfinder?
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
            session.startRunning()
            run.send(session.isRunning ? .ready : .unavailable)
        }
    }

    func update(_ layout: Viewfinder) {
        queue.async { [self] in viewfinder = layout }
    }

    func shutter() {
        queue.async { [self] in
            guard let current, !current.cancelled, let viewfinder, gate.manual() else { return }
            capture(current, viewfinder: viewfinder)
        }
    }

    func stop() {
        queue.async { [self] in
            current = nil
            gate.reset()
            if session.isRunning { session.stopRunning() }
        }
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
        camera = device
        return true
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let current, !current.cancelled, !gate.isCapturing, let camera, let viewfinder,
              ContinuousClock.now >= nextFrame,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        nextFrame = .now + .milliseconds(120)
        let focused = !camera.isAdjustingFocus
        let exposed = !camera.isAdjustingExposure
        let reading = autoreleasepool { try? CameraOCR.live(pixels, viewfinder: viewfinder) }
            ?? CameraText(title: [], footer: [])
        let focusStable = focused && !camera.isAdjustingFocus
        let exposureStable = exposed && !camera.isAdjustingExposure
        current.send(.live(reading, stable: focusStable && exposureStable))
        if gate.observe(
            reading.singleTitle?.text ?? "", focusStable: focusStable, exposureStable: exposureStable
        ) {
            capture(current, viewfinder: viewfinder)
        }
    }

    private func capture(_ run: CameraRun, viewfinder: Viewfinder) {
        guard !run.cancelled, session.isRunning, photos.connection(with: .video)?.isActive == true else {
            gate.reset()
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
            readers.removeValue(forKey: id)
            guard current === run, !run.cancelled else { return }
            gate.finish(title: result?.singleTitle?.text)
            if let result, !result.title.isEmpty || !result.footer.isEmpty {
                run.send(.recognized(result))
            } else {
                run.send(.unreadable)
            }
        }
    }
}
