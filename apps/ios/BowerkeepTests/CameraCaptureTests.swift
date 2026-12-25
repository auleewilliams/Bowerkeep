import Foundation
import Testing
@testable import Bowerkeep

private actor PermissionStub: CameraAuthorizing {
    let initial: CameraAccess
    let answer: CameraAccess
    private(set) var prompts = 0

    init(_ initial: CameraAccess, answer: CameraAccess = .denied) {
        self.initial = initial
        self.answer = answer
    }

    func currentAccess() -> CameraAccess { initial }

    func requestAccess() -> CameraAccess {
        prompts += 1
        return answer
    }
}

struct CameraCaptureTests {
    @Test func neitherAnAutomatedUILaunchNorAUnitTestHostMayOpenThePhysicalCamera() {
        #expect(DeviceAuthorization.isTestLaunch(["BOWERKEEP_UI_TEST": "1"]))
        #expect(DeviceAuthorization.isTestLaunch(["XCTestConfigurationFilePath": "Synthetic.xctestconfiguration"]))
        #expect(DeviceAuthorization.isTestLaunch(["XCTestBundlePath": "Synthetic.xctest"]))
        #expect(!DeviceAuthorization.isTestLaunch([:]))
    }

    @Test(arguments: [CameraAccess.authorized, .denied, .restricted, .unavailable])
    func knownPermissionDoesNotReprompt(_ state: CameraAccess) async {
        let stub = PermissionStub(state)
        let resolved = await CameraAccess.resolve(using: stub)
        #expect(resolved == state)
        #expect(resolved.canCapture == (state == .authorized))
        let prompts = await stub.prompts
        #expect(prompts == 0)
    }

    @Test(arguments: [CameraAccess.authorized, .denied, .restricted, .unavailable])
    func anUndecidedPermissionAsksOnceAndRespectsTheResult(_ answer: CameraAccess) async {
        let stub = PermissionStub(.undetermined, answer: answer)
        let resolved = await CameraAccess.resolve(using: stub)
        #expect(resolved == answer)
        let prompts = await stub.prompts
        #expect(prompts == 1)
    }

    @Test func captureNeedsThreeConsecutiveStableReadingsAndOnlyFiresOnce() {
        var gate = CaptureGate()
        #expect(gate.observe("Summer Rain", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("Summer Rain", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe(" summer   RAIN ", focusStable: true, exposureStable: true) == true)
        #expect(gate.manual() == false)
        for _ in 0..<4 {
            #expect(gate.observe("Summer Rain", focusStable: true, exposureStable: true) == false)
        }
        gate.finish()
        for _ in 0..<4 {
            #expect(gate.observe("Summer Rain", focusStable: true, exposureStable: true) == false)
        }
        #expect(gate.observe("Winter Fog", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("Winter Fog", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("Winter Fog", focusStable: true, exposureStable: true) == true)
    }

    @Test func changingTitleLostFocusAndUnstableExposureResetTheSequence() {
        var gate = CaptureGate()
        for interruption in [("Hollow Lake", true, true), ("", true, true),
                             ("Quiet Gate", false, true), ("Quiet Gate", true, false)] {
            #expect(gate.observe("Quiet Gate", focusStable: true, exposureStable: true) == false)
            #expect(gate.observe("Quiet Gate", focusStable: true, exposureStable: true) == false)
            #expect(gate.observe(interruption.0, focusStable: interruption.1, exposureStable: interruption.2) == false)
        }
        #expect(gate.observe("Quiet Gate", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("Quiet Gate", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("Quiet Gate", focusStable: true, exposureStable: true) == true)
    }

    @Test func manualShutterRemainsAvailableForAnIdenticalCopyButCannotOverlap() {
        var gate = CaptureGate()
        #expect(gate.manual() == true)
        #expect(gate.manual() == false)
        gate.finish()
        #expect(gate.manual() == true)
        gate.reset()
        #expect(gate.observe("Aster", focusStable: true, exposureStable: true) == false)
        #expect(gate.manual() == true)
        #expect(gate.manual() == false)
    }

    @Test func guideMapsIntoThePortraitAspectFillCropWithVisionCoordinates() throws {
        // A 600 x 800 image fills a 400 x 800 preview, hiding 100 pixels at each side.
        let preview = CGSize(width: 400, height: 800)
        let image = CGSize(width: 600, height: 800)
        let guide = CGRect(x: 60, y: 152, width: 280, height: 392)
        let crop = try #require(CardCrop(guide: guide, preview: preview, image: image))
        let expected = CGRect(x: 160.0 / 600, y: 256.0 / 800, width: 280.0 / 600, height: 392.0 / 800)
        #expect(abs(crop.card.minX - expected.minX) < 0.0001)
        #expect(abs(crop.card.minY - expected.minY) < 0.0001)
        #expect(abs(crop.card.width - expected.width) < 0.0001)
        #expect(abs(crop.card.height - expected.height) < 0.0001)
        #expect(crop.card.contains(crop.title))
        #expect(crop.card.contains(crop.footer))
        #expect(crop.title.minY > crop.card.midY)
        #expect(crop.footer.maxY < crop.card.midY)
        #expect(crop.title.height < crop.card.height * 0.2)
        #expect(crop.footer.height < crop.card.height * 0.2)
        #expect(!crop.title.intersects(crop.footer))
        #expect(CardCrop(guide: .zero, preview: preview, image: image) == nil)
        #expect(CardCrop(guide: guide, preview: .zero, image: image) == nil)
        #expect(CardCrop(guide: guide, preview: preview, image: .zero) == nil)
        #expect(CardCrop(guide: guide.offsetBy(dx: -80, dy: 0), preview: preview, image: image) == nil)
    }

    @Test func aWidePreviewAlsoAccountsForTheVerticalCrop() throws {
        let crop = try #require(CardCrop(
            guide: CGRect(x: 100, y: 50, width: 200, height: 280),
            preview: CGSize(width: 400, height: 400), image: CGSize(width: 800, height: 1200)
        ))
        #expect(abs(crop.card.minY - 170.0 / 600) < 0.0001)
        #expect(abs(crop.card.height - 280.0 / 600) < 0.0001)
        #expect(abs(crop.card.minX - 0.25) < 0.0001)
    }

    // Synthetic ownership probes stand in for the short-lived camera buffer. No pixels or files.
    private final class Frame {}

    @Test func recognitionReleasesTheFrameOnSuccessOrError() throws {
        enum ReadError: Error { case unreadable }
        weak var observed: Frame?
        let result = try StillRecognition.read(
            frame: { let item = Frame(); observed = item; return item },
            cancelled: { false },
            recognize: { item in
                #expect(item === observed)
                return "River Gate"
            }
        )
        #expect(result == "River Gate")
        #expect(observed == nil)
        #expect(throws: ReadError.self) {
            try StillRecognition.read(
                frame: { let item = Frame(); observed = item; return item },
                cancelled: { false },
                recognize: { _ -> String in throw ReadError.unreadable }
            )
        }
        #expect(observed == nil)
    }

    @Test func cancellationRejectsLateResultsAndDropsTheFrame() {
        weak var observed: Frame?
        var cancelled = true
        var loads = 0
        func load() -> Frame {
            loads += 1
            let item = Frame()
            observed = item
            return item
        }
        #expect(throws: CancellationError.self) {
            try StillRecognition.read(frame: load, cancelled: { cancelled }, recognize: { _ in "Late" })
        }
        #expect(loads == 0)
        cancelled = false
        #expect(throws: CancellationError.self) {
            try StillRecognition.read(frame: load, cancelled: { cancelled }, recognize: { _ in
                cancelled = true
                return "Late"
            })
        }
        #expect(loads == 1)
        #expect(observed == nil)
    }

    @Test func liveAndStillSpellingsBothSuppressARepeatedCapture() {
        var gate = CaptureGate()
        for _ in 0..<2 {
            #expect(gate.observe("Mist Fali", focusStable: true, exposureStable: true) == false)
        }
        #expect(gate.observe("Mist Fali", focusStable: true, exposureStable: true) == true)
        gate.finish(title: "Mist Fall")
        for title in ["Mist Fali", "Mist Fall"] {
            for _ in 0..<4 {
                #expect(gate.observe(title, focusStable: true, exposureStable: true) == false)
            }
        }
        for _ in 0..<2 {
            #expect(gate.observe("Pale Moss", focusStable: true, exposureStable: true) == false)
        }
        #expect(gate.observe("Pale Moss", focusStable: true, exposureStable: true) == true)
        gate.finish()
        #expect(gate.manual() == true)
    }

    @Test func aChangeBetweenSampledFramesRestartsTheStreak() {
        var gate = CaptureGate()
        for revision: UInt64 in [0, 0, 1, 1, 3, 3] {
            let captured = gate.observe("Aster", focusStable: true, exposureStable: true, revision: revision)
            #expect(!captured)
        }
        let third = gate.observe("Aster", focusStable: true, exposureStable: true, revision: 3)
        #expect(third)
    }

    @Test func cancelledDuringBufferCreationDoesNotRunVision() {
        var cancelled = false
        weak var observed: Frame?
        var reads = 0
        #expect(throws: CancellationError.self) {
            try StillRecognition.read(
                frame: {
                    let item = Frame()
                    observed = item
                    cancelled = true
                    return item
                },
                cancelled: { cancelled },
                recognize: { _ in
                    reads += 1
                    return "Discard"
                }
            )
        }
        #expect(observed == nil)
        #expect(reads == 0)
    }

    @Test func viewfinderAndSessionMustBothBeReadyAfterEachStart() {
        var readiness = CameraReadiness()
        let layout = Viewfinder(
            guide: CGRect(x: 50, y: 150, width: 250, height: 350),
            preview: CGSize(width: 400, height: 800)
        )
        readiness.started()
        #expect(!readiness.canCapture)
        readiness.update(Viewfinder(guide: .zero, preview: layout.preview))
        #expect(!readiness.canCapture)
        readiness.update(layout)
        #expect(readiness.canCapture)
        readiness.stop()
        #expect(!readiness.canCapture)
        #expect(readiness.viewfinder == nil)
        readiness.started()
        #expect(!readiness.canCapture)
        readiness.stop()
        readiness.update(layout)
        #expect(!readiness.canCapture)
        readiness.started()
        #expect(readiness.canCapture)
    }

    @Test func stopCancelsInFlightRecognitionBeforeItCanDeliverAReading() {
        let run = CameraRun { _ in Issue.record("Cancelled results must not be delivered") }
        let unlocked = DispatchSemaphore(value: 0)
        weak var observed: Frame?
        #expect(throws: CancellationError.self) {
            try StillRecognition.read(
                frame: {
                    let item = Frame()
                    observed = item
                    return item
                },
                cancelled: { run.cancelled },
                recognize: { _ in
                    try run.withCancellation(onCancel: { unlocked.signal() }) {
                        DispatchQueue.global().async { run.cancel() }
                        let signal = unlocked.wait(timeout: .now() + 3)
                        #expect(signal == .success)
                        return "Too late"
                    }
                }
            )
        }
        #expect(observed == nil)
        #expect(run.cancelled)
        #expect(throws: CancellationError.self) {
            try run.withCancellation(onCancel: {}) {
                Issue.record("Work started after cancellation")
            }
        }
    }

    @Test func completedRequestsUnregisterBeforeTheRunStops() throws {
        let run = CameraRun { _ in }
        let answer = try run.withCancellation(onCancel: { Issue.record("Cancelled completed work") }) { 42 }
        #expect(answer == 42)
        run.cancel()
        run.cancel()
        #expect(run.cancelled)
    }
}
