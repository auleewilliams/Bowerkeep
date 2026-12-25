import Foundation
import Observation

@MainActor @Observable
final class ScanCameraModel {
    private let permission: any CameraAuthorizing
    private let deliver: @MainActor (UUID, CardEvidence, ScanTrigger) -> Void
    let camera: any CameraSource
    private var generation = UUID()
    private var running = false
    private var ready = false
    private var layout: Viewfinder?
    // CaptureGate remembers the most recent live title, even during focus
    // changes. An immediate manual retry can arrive before the next frame.
    private var lastLiveTitle = ""
    @ObservationIgnored private var activeCaptureID: UUID?
    @ObservationIgnored private var manualCaptureID: UUID?
    @ObservationIgnored private var lastDelivered: StillKey?
    @ObservationIgnored private var capturedLiveTitle = ""
    @ObservationIgnored private var capturedLiveFooter: Footer = [:]
    @ObservationIgnored private var capturedLivePair: CardEvidence.Footer?
    @ObservationIgnored private var stillFooter: Footer = [:]
    @ObservationIgnored private var changedFooter: Footer = [:]
    private var retryTitle: String?
    private(set) var access: CameraAccess = .undetermined
    private(set) var isCapturing = false
    private(set) var stable = false
    var unreadable: Bool {
        guard let retryTitle else { return false }
        return !stable || lastLiveTitle.isEmpty || lastLiveTitle == retryTitle
    }
    private(set) var live: CameraText?
    private(set) var still: CameraText?
    private(set) var captureID: UUID?

    init(
        permission: any CameraAuthorizing, camera: any CameraSource,
        deliver: @escaping @MainActor (UUID, CardEvidence, ScanTrigger) -> Void = { _, _, _ in }
    ) {
        self.permission = permission
        self.camera = camera
        self.deliver = deliver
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
        manualCaptureID = activeCaptureID
        camera.shutter()
    }

    func stop() {
        generation = UUID()
        if running { camera.stop() }
        running = false
        ready = false
        stable = false
        isCapturing = false
        activeCaptureID = nil
        retryTitle = nil
        lastLiveTitle = ""
        live = nil
        clearLock()
    }

    private func clearLock() {
        still = nil
        captureID = nil
        capturedLiveTitle = ""
        capturedLiveFooter = [:]
        capturedLivePair = nil
        stillFooter = [:]
        changedFooter = [:]
    }

    // Fast OCR can find a new spelling while the same card is still in view.
    // Keep only normalized fields across pauses, never the frame or raw lines.
    private struct StillKey: Equatable {
        let title: String
        let code: String
        let number: String
        let year: Int?
        let face: OCRLine.Face

        init?(_ evidence: CardEvidence) {
            guard evidence.evidenceIssue == nil, let title = evidence.title.value,
                  let code = evidence.setCode.value, let number = evidence.collectorNumber.value,
                  evidence.language.value == nil || evidence.language.value == "en" else { return nil }
            self.title = CaptureGate.key(title)
            self.code = code.lowercased()
            self.number = number.lowercased()
            year = evidence.copyrightYear.value
            face = evidence.face
        }
    }

    private enum Field { case set, collector, language }
    private typealias Footer = [Field: String]

    /// Only compare fields from a single frame. Missing lines and uncertain
    /// repairs cannot establish that the card inside the guide has changed.
    private func footer(of evidence: CardEvidence) -> Footer {
        var fields: Footer = [:]
        if !evidence.setCode.needsReview { fields[.set] = evidence.setCode.value }
        if !evidence.collectorNumber.needsReview {
            fields[.collector] = evidence.collectorNumber.value?.lowercased()
        }
        if !evidence.language.needsReview { fields[.language] = evidence.language.value }
        return fields
    }

    /// Keep the accurate reading while fast OCR repeats its original spelling.
    /// One noisy line should not clear the lock. Two identical changes to the
    /// footer can signal a different printing of a card with the same title.
    private func matchesLock(_ still: CameraText, title: String, live: CameraText) -> Bool {
        guard !title.isEmpty, title == capturedLiveTitle ||
                title == CaptureGate.key(still.singleTitle?.text ?? "") else { return false }
        let changes = footer(of: live.evidence).filter { field, value in
            guard let original = stillFooter[field] ?? capturedLiveFooter[field] else { return false }
            return value != original && value != capturedLiveFooter[field]
        }
        defer { changedFooter = changes }
        return !changes.contains { changedFooter[$0.key] == $0.value }
    }

    private func receive(_ event: CameraEvent) {
        switch event {
        case .ready:
            if let layout, layout.crop(for: layout.preview) == nil { return }
            ready = true
        case let .live(text, steady):
            live = text
            stable = steady
            lastLiveTitle = CaptureGate.key(text.singleTitle?.text ?? "")
            if let still, !steady || !matchesLock(still, title: lastLiveTitle, live: text) {
                clearLock()
            }
        case .capturing:
            guard !isCapturing else { return }
            clearLock()
            if stable, let live {
                let evidence = live.evidence
                capturedLiveTitle = lastLiveTitle
                capturedLiveFooter = footer(of: evidence)
                capturedLivePair = evidence.reliableFooter
            }
            activeCaptureID = UUID()
            isCapturing = true
            retryTitle = nil
        case let .recognized(text):
            // Accept a standalone reading for display only. A still can file
            // exactly once, even after a live frame has cleared its screen lock.
            let id = activeCaptureID
            if id == nil {
                guard captureID == nil else { return }
                clearLock()
            }
            let trigger: ScanTrigger = id != nil && id == manualCaptureID ? .shutter : .automatic
            let evidence = text.evidence
            if !trigger.keepsLiveReading(capturedLivePair, for: evidence.reliableFooter) {
                clearLock()
            }
            activeCaptureID = nil
            isCapturing = false
            live = nil
            still = text
            stillFooter = footer(of: evidence)
            captureID = id
            // Keep the footer for review even if the title is missing or contested.
            retryTitle = CaptureGate.key(text.singleTitle?.text ?? "").isEmpty ? lastLiveTitle : nil
            // A live frame can clear the lock before SwiftUI renders. Hand off this
            // still's evidence here instead of observing changes to the displayed text.
            if let id {
                let key = StillKey(evidence)
                if trigger == .automatic, let key, key == lastDelivered { return }
                lastDelivered = key
                deliver(id, evidence, trigger)
            }
        case .unreadable:
            activeCaptureID = nil
            isCapturing = false
            live = nil
            stable = false
            // The gate suppresses another automatic capture of the same title.
            // Keep the manual retry cue visible for as long as that card remains.
            retryTitle = lastLiveTitle
            clearLock()
        case .unavailable:
            stop()
            access = .unavailable
        }
    }
}
