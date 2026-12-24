import Foundation
import Observation

@MainActor @Observable
final class ScanCameraModel {
    private let permission: any CameraAuthorizing
    let camera: any CameraSource
    private var generation = UUID()
    private var running = false
    private var ready = false
    private(set) var access: CameraAccess = .undetermined
    private(set) var isCapturing = false
    private(set) var stable = false
    private(set) var unreadable = false
    private(set) var live: CameraText?
    private(set) var still: CameraText?
    private(set) var captureID: UUID?

    init(permission: any CameraAuthorizing, camera: any CameraSource) {
        self.permission = permission
        self.camera = camera
    }

    var canShoot: Bool { running && ready && !isCapturing && access.canCapture }

    func start() async {
        stop()
        let token = generation
        let result = await CameraAccess.resolve(using: permission)
        guard !Task.isCancelled, token == generation else { return }
        access = result
        guard access.canCapture else { return }
        running = true
        camera.start { [weak self] event in
            guard let self, generation == token else { return }
            receive(event)
        }
    }

    func shutter() {
        guard canShoot else { return }
        isCapturing = true
        unreadable = false
        camera.shutter()
    }

    func stop() {
        generation = UUID()
        if running { camera.stop() }
        running = false
        ready = false
        stable = false
        isCapturing = false
        unreadable = false
        live = nil
        still = nil
        captureID = nil
    }

    private func receive(_ event: CameraEvent) {
        switch event {
        case .ready:
            ready = true
        case let .live(text, steady):
            live = text
            stable = steady
        case .capturing:
            isCapturing = true
            unreadable = false
        case let .recognized(text):
            isCapturing = false
            still = text
            captureID = UUID()
            unreadable = false
        case .unreadable:
            isCapturing = false
            still = nil
            unreadable = true
        case .unavailable:
            stop()
            access = .unavailable
        }
    }
}
