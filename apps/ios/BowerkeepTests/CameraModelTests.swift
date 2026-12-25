import AVFoundation
import Testing
@testable import Bowerkeep

private struct AccessResult: CameraAuthorizing {
    let access: CameraAccess
    func currentAccess() async -> CameraAccess { access }
    func requestAccess() async -> CameraAccess { access }
}

private actor DelayedAccess: CameraAuthorizing {
    private var beforeGrant: (@MainActor @Sendable () -> Void)?

    func duringPrompt(_ action: @escaping @MainActor @Sendable () -> Void) {
        beforeGrant = action
    }

    func currentAccess() -> CameraAccess { .undetermined }

    func requestAccess() async -> CameraAccess {
        let action = beforeGrant
        beforeGrant = nil
        await action?()
        return .authorized
    }
}

@MainActor
private final class CameraDouble: CameraSource {
    let previewLayer: AVCaptureVideoPreviewLayer? = nil
    var callbacks: [CameraEventHandler] = []
    var shutters = 0
    var stops = 0
    var layouts: [Viewfinder] = []

    func start(_ handler: @escaping CameraEventHandler) {
        callbacks.append(handler)
        handler(.ready)
    }

    func shutter() { shutters += 1 }
    func update(_ viewfinder: Viewfinder) {
        layouts.append(viewfinder)
        if viewfinder.crop(for: viewfinder.preview) != nil { callbacks.last?(.ready) }
    }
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

    @Test func movingOrRemovingACardClearsTheOldLockAndErrorsCannotMaskTheNextReading() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let blank = CameraText(title: [], footer: [])
        let next = CameraText(title: [.init(text: "Pale Moss", confidence: 0.92)], footer: [])
        callback(.recognized(reading))
        callback(.live(reading, stable: true))
        #expect(model.still == reading)
        callback(.live(blank, stable: false))
        #expect(model.still == nil)
        #expect(!model.stable)

        callback(.recognized(reading))
        callback(.live(next, stable: true))
        #expect(model.still == nil)
        #expect(model.live == next)
        callback(.recognized(next))
        callback(.capturing)
        #expect(model.still == nil)
        callback(.unreadable)
        #expect(model.unreadable)
        callback(.live(reading, stable: true))
        #expect(!model.unreadable)
        #expect(model.live == reading)
    }

    @Test func aLayoutChangeDuringAuthorizationCannotBeOverwrittenByAnEarlierGuide() async {
        let source = CameraDouble()
        let permission = DelayedAccess()
        let model = ScanCameraModel(permission: permission, camera: source)
        let preview = CGSize(width: 400, height: 800)
        let invalid = Viewfinder(guide: .zero, preview: preview)
        let current = Viewfinder(guide: CGRect(x: 70, y: 150, width: 250, height: 350), preview: preview)
        model.update(invalid)
        await permission.duringPrompt { model.update(current) }
        await model.start()
        #expect(source.layouts == [current])
        #expect(model.canShoot)
        model.update(invalid)
        #expect(!model.canShoot)
        model.shutter()
        #expect(source.shutters == 0)
        model.update(current)
        #expect(model.canShoot)
        model.stop()
        await model.start()
        #expect(source.layouts == [current, invalid, current, current])
    }

    @Test func fastReadingsOfTheSameCardDoNotEraseAnAccurateCorrection() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let fast = CameraText(title: [.init(text: "Mist Fali", confidence: 0.73)], footer: [])
        let accurate = CameraText(title: [.init(text: "Mist Fall", confidence: 0.97)], footer: reading.footer)
        callback(.live(fast, stable: true))
        callback(.capturing)
        callback(.recognized(accurate))
        let identifier = try #require(model.captureID)
        for title in ["Mist Fali", "mist   FALL", " MIST  FALI "] {
            let next = CameraText(title: [.init(text: title, confidence: 0.82)], footer: [])
            callback(.live(next, stable: true))
            #expect(model.still == accurate)
            #expect(model.captureID == identifier)
        }
        callback(.live(fast, stable: false))
        #expect(model.still == nil)
        #expect(model.captureID == nil)
    }

    @Test func aConsistentlyDifferentFooterInvalidatesThePreviousLockEvenWithTheSameTitle() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let other = CameraText(title: reading.title, footer: [.init(text: "ALT • EN", confidence: 0.86)])
        let repeated = CameraText(title: reading.title, footer: [.init(text: "ALT • EN", confidence: 0.89)])
        callback(.live(reading, stable: true))
        callback(.capturing)
        callback(.recognized(reading))
        callback(.live(other, stable: true))
        callback(.live(reading, stable: true))
        callback(.live(other, stable: true))
        #expect(model.still == reading)
        callback(.live(repeated, stable: true))
        #expect(model.still == nil)
        #expect(model.captureID == nil)
        #expect(model.live == repeated)
        #expect(model.canShoot)
        #expect(source.shutters == 0)
    }
}
