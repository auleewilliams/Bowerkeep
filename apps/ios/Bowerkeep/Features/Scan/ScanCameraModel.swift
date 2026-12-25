import Foundation
import Observation

@MainActor @Observable
final class ScanCameraModel {
    private let permission: any CameraAuthorizing
    let camera: any CameraSource
    private var generation = UUID()
    private var running = false
    private var ready = false
    private var layout: Viewfinder?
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

    /// A sheet or a permission prompt can interrupt the camera while the view changes size.
    /// Keep the latest geometry across restarts and forward it only to an active source.
    func update(_ viewfinder: Viewfinder) {
        layout = viewfinder
        if viewfinder.crop(for: viewfinder.preview) == nil { ready = false }
        if running { camera.update(viewfinder) }
    }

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
        if running, let layout { camera.update(layout) }
    }

    func shutter() {
        guard canShoot else { return }
        receive(.capturing)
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
            if let layout, layout.crop(for: layout.preview) == nil { return }
            ready = true
        case let .live(text, steady):
            live = text
            stable = steady
            let title = text.singleTitle?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !steady || title.isEmpty || title != still?.singleTitle?.text {
                still = nil
                captureID = nil
            }
            if steady && !title.isEmpty { unreadable = false }
        case .capturing:
            isCapturing = true
            unreadable = false
            still = nil
            captureID = nil
        case let .recognized(text):
            isCapturing = false
            live = nil
            still = text
            captureID = UUID()
            unreadable = false
        case .unreadable:
            isCapturing = false
            live = nil
            stable = false
            still = nil
            captureID = nil
            unreadable = true
        case .unavailable:
            stop()
            access = .unavailable
        }
    }
}
