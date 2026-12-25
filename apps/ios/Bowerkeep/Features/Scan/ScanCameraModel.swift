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
    @ObservationIgnored private var capturedLiveTitle = ""
    @ObservationIgnored private var changedFooter: String?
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
        clearLock()
    }

    private func clearLock() {
        still = nil
        captureID = nil
        capturedLiveTitle = ""
        changedFooter = nil
    }

    /// Keep the accurate reading while fast OCR repeats its original spelling.
    /// One noisy line should not clear the lock. Two identical changes to the
    /// footer can signal a different printing of a card with the same title.
    private func matchesLock(_ still: CameraText, title: String, live: CameraText) -> Bool {
        guard !title.isEmpty, title == capturedLiveTitle ||
                title == CaptureGate.key(still.singleTitle?.text ?? "") else { return false }
        let footer = CaptureGate.key(live.footer.map(\.text).joined(separator: " "))
        let original = CaptureGate.key(still.footer.map(\.text).joined(separator: " "))
        guard !footer.isEmpty, footer != original else {
            changedFooter = nil
            return true
        }
        if footer == changedFooter { return false }
        changedFooter = footer
        return true
    }

    private func receive(_ event: CameraEvent) {
        switch event {
        case .ready:
            if let layout, layout.crop(for: layout.preview) == nil { return }
            ready = true
        case let .live(text, steady):
            live = text
            stable = steady
            let title = CaptureGate.key(text.singleTitle?.text ?? "")
            if let still, !steady || !matchesLock(still, title: title, live: text) {
                clearLock()
            }
            if steady && !title.isEmpty { unreadable = false }
        case .capturing:
            guard !isCapturing else { return }
            clearLock()
            if stable { capturedLiveTitle = CaptureGate.key(live?.singleTitle?.text ?? "") }
            isCapturing = true
            unreadable = false
        case let .recognized(text):
            if !isCapturing { clearLock() }
            isCapturing = false
            live = nil
            still = text
            captureID = UUID()
            unreadable = false
        case .unreadable:
            isCapturing = false
            live = nil
            stable = false
            clearLock()
            unreadable = true
        case .unavailable:
            stop()
            access = .unavailable
        }
    }
}
