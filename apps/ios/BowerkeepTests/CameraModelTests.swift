import AVFoundation
import Testing
@testable import Bowerkeep

private struct AccessResult: CameraAuthorizing {
    let access: CameraAccess
    func currentAccess() async -> CameraAccess { access }
    func requestAccess() async -> CameraAccess { access }
}

@MainActor
private final class CameraDouble: CameraSource {
    let previewLayer: AVCaptureVideoPreviewLayer? = nil
    var callbacks: [CameraEventHandler] = []
    var shutters = 0
    var stops = 0

    func start(_ handler: @escaping CameraEventHandler) {
        callbacks.append(handler)
        handler(.ready)
    }

    func shutter() { shutters += 1 }
    func update(_ viewfinder: Viewfinder) {}
    func stop() { stops += 1 }
}

@MainActor
struct CameraModelTests {
    private let reading = CameraText(
        title: [.init(text: "River Gate", confidence: 0.96)],
        footer: [.init(text: "TST • EN", confidence: 0.93)]
    )

    @Test(arguments: [CameraAccess.denied, .restricted, .unavailable])
    func deniedAccessNeverStartsCapture(_ access: CameraAccess) async {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: access), camera: source)
        await model.start()
        #expect(model.access == access)
        #expect(!model.canShoot)
        model.shutter()
        #expect(source.callbacks.isEmpty)
        #expect(source.shutters == 0)
    }

    @Test func lateResultsCannotEscapeAfterStoppingOrRestarting() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let old = try #require(source.callbacks.first)
        #expect(model.canShoot)
        model.shutter()
        model.shutter()
        #expect(source.shutters == 1)
        #expect(!model.canShoot)
        old(.recognized(reading))
        #expect(model.still == reading)
        #expect(model.canShoot)
        model.stop()
        #expect(source.stops == 1)
        #expect(!model.canShoot)
        old(.recognized(reading))
        #expect(model.still == nil)

        await model.start()
        try #require(source.callbacks.count == 2)
        old(.recognized(reading))
        old(.unavailable)
        #expect(model.still == nil)
        #expect(model.canShoot)
        source.callbacks[1](.capturing)
        #expect(!model.canShoot)
        source.callbacks[1](.unreadable)
        #expect(model.canShoot)
        #expect(model.still == nil)
        source.callbacks[1](.unavailable)
        #expect(!model.canShoot)
        #expect(model.access == .unavailable)
        #expect(source.stops == 2)
    }

    @Test func aLiveReadingCannotPassAsAnAccurateStill() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        callback(.live(reading, stable: true))
        #expect(model.live == reading)
        #expect(model.still == nil)
        callback(.recognized(reading))
        #expect(model.still == reading)
        model.stop()
        #expect(model.live == nil)
        #expect(model.still == nil)
    }
}
