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

    @Test func onlyAccurateReadingsReachTheSessionEvenIfAFastFrameImmediatelyClearsTheLock() async throws {
        let source = CameraDouble()
        var received: [UUID: CardEvidence] = [:]
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { id, evidence, _ in
            received[id] = evidence
        }
        await model.start()
        let deliver = try #require(source.callbacks.first)
        deliver(.live(reading, stable: true))
        deliver(.capturing)
        #expect(received.isEmpty)
        deliver(.recognized(reading))
        let first = try #require(model.captureID)
        deliver(.live(CameraText(title: [], footer: []), stable: false))
        #expect(model.captureID == nil)
        #expect(received[first] == reading.evidence)
        model.shutter()
        deliver(.recognized(reading))
        #expect(received.count == 2)
        model.stop()
        deliver(.recognized(reading))
        #expect(received.count == 2)
    }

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

    @Test(arguments: [["R 0042"], ["TST • EN", "R 42"], ["TST • EN"], ["R 0047"]])
    func partialOrCorrectedFastFootersCannotEraseAnAccurateReading(_ footer: [String]) async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let accurate = CameraText(
            title: reading.title,
            footer: [.init(text: "R 0042", confidence: 0.99)] + reading.footer
        )
        let fast = CameraText(title: reading.title, footer: footer.map { .init(text: $0, confidence: 0.88) })
        callback(.live(fast, stable: true))
        callback(.capturing)
        callback(.recognized(accurate))
        let identifier = try #require(model.captureID)
        for _ in 0..<3 { callback(.live(fast, stable: true)) }
        #expect(model.still == accurate)
        #expect(model.captureID == identifier)
    }

    @Test func aRepeatedChangeInCollectorNumberSurvivesLineReorderingAndNumericPadding() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let original = CameraText(
            title: reading.title, footer: [.init(text: "R 0042", confidence: 0.99)] + reading.footer
        )
        callback(.live(original, stable: true))
        callback(.capturing)
        callback(.recognized(original))
        let first = CameraText(title: reading.title, footer: [.init(text: "R 0043", confidence: 0.92)])
        callback(.live(first, stable: true))
        #expect(model.still == original)
        let second = CameraText(
            title: reading.title, footer: reading.footer + [.init(text: "R 43", confidence: 0.91)]
        )
        callback(.live(second, stable: true))
        #expect(model.still == nil)
        #expect(model.captureID == nil)
        #expect(model.live == second)
    }

    @Test func anUnreadableStillKeepsTheManualRetryPromptForTheSuppressedTitle() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        callback(.live(reading, stable: true))
        callback(.capturing)
        callback(.unreadable)
        for _ in 0..<4 { callback(.live(reading, stable: true)) }
        #expect(model.unreadable)
        #expect(model.canShoot)
        model.shutter()
        #expect(source.shutters == 1)
        #expect(!model.unreadable)
        callback(.recognized(reading))
        #expect(model.still == reading)
    }

    @Test func anUnstableShutterAndAnImmediateRetryKeepTheSuppressedTitle() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        callback(.live(reading, stable: false))
        for _ in 0..<2 {
            model.shutter()
            #expect(!model.unreadable)
            callback(.capturing)
            callback(.unreadable)
            #expect(model.unreadable)
        }
        #expect(source.shutters == 2)
        callback(.live(reading, stable: true))
        #expect(model.unreadable)
        #expect(model.canShoot)
    }

    @Test func oneNoisyObservationCannotPermanentlyHideARetryForTheSuppressedCard() async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        callback(.live(reading, stable: true))
        callback(.capturing)
        callback(.unreadable)
        let other = CameraText(title: [.init(text: "Pale Moss", confidence: 0.92)], footer: [])
        callback(.live(other, stable: true))
        #expect(!model.unreadable)
        callback(.live(reading, stable: true))
        #expect(model.unreadable)
        model.shutter()
        callback(.recognized(reading))
        callback(.live(reading, stable: true))
        #expect(!model.unreadable)
    }

    @Test(arguments: [[], [" "], ["River Gate", "Pale Moss"]])
    func unconfirmedTitlesOfferRetryWithoutDroppingFooterEvidence(_ titles: [String]) async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let callback = try #require(source.callbacks.first)
        let partial = CameraText(title: titles.map { .init(text: $0, confidence: 0.95) }, footer: reading.footer)
        callback(.live(reading, stable: true))
        callback(.capturing)
        callback(.recognized(partial))
        let id = try #require(model.captureID)
        #expect(model.unreadable)
        #expect(model.still == partial)
        callback(.live(reading, stable: true))
        #expect(model.unreadable)
        #expect(model.captureID == id)
        #expect(model.still?.evidence.setCode.value == "TST")
        #expect(model.canShoot)
        model.stop()
        #expect(!model.unreadable)
        #expect(model.still == nil)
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

extension CameraModelTests {
    @Test func oneCaptureCanOnlyDeliverOnceEvenIfTheSameCallbackArrivesAfterLockLoss() async throws {
        let source = CameraDouble()
        var delivered: [UUID] = []
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { id, _, _ in
            delivered.append(id)
        }
        await model.start()
        let callback = try #require(source.callbacks.first)
        callback(.capturing)
        callback(.recognized(reading))
        let first = try #require(model.captureID)
        callback(.recognized(reading))
        #expect(model.captureID == first)
        callback(.live(CameraText(title: [], footer: []), stable: false))
        callback(.recognized(reading))
        #expect(delivered == [first])
        model.shutter()
        callback(.capturing)
        callback(.recognized(reading))
        let second = try #require(model.captureID)
        #expect(second != first)
        #expect(delivered == [first, second])
        model.shutter()
        callback(.unreadable)
        callback(.recognized(reading))
        #expect(delivered == [first, second])
    }
}

extension CameraModelTests {
    @Test(arguments: [false, true])
    func aNewLiveTypoCannotFileTheSameAccurateReadingTwice(firstWasManual: Bool) async throws {
        let source = CameraDouble()
        var received: [(UUID, CardEvidence)] = []
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { id, evidence, _ in
            received.append((id, evidence))
        }
        let original = CameraText(
            title: reading.title,
            footer: [.init(text: "R 0042", confidence: 0.95), .init(text: "TST • EN", confidence: 0.95)]
        )
        await model.start()
        let initial = try #require(source.callbacks.last)
        if firstWasManual {
            model.shutter()
        } else {
            for _ in 0..<3 { initial(.live(original, stable: true)) }
        }
        initial(.capturing)
        initial(.recognized(original))
        try #require(received.count == 1)
        let first = received[0].0
        model.stop()
        await model.start()
        let send = try #require(source.callbacks.last)
        let typo = CameraText(title: [.init(text: "Rlver Gate", confidence: 0.93)], footer: original.footer)
        for _ in 0..<3 { send(.live(typo, stable: true)) }
        send(.capturing)
        let repeated = CameraText(
            title: [.init(text: "RIVER GATE", confidence: 0.91)],
            footer: [.init(text: "TST • EN", confidence: 0.88), .init(text: "R 42", confidence: 0.92)]
        )
        send(.recognized(repeated))
        #expect(received.map { $0.0 } == [first])
        #expect(model.canShoot)
        #expect(model.still == repeated)

        model.shutter()
        send(.capturing)
        send(.recognized(original))
        #expect(received.count == 2)
        #expect(received.last?.0 != first)
        let different = CameraText(
            title: reading.title,
            footer: [.init(text: "R 0091", confidence: 0.95), .init(text: "GLD • EN", confidence: 0.98)]
        )
        send(.live(CameraText(title: [.init(text: "River Gafe", confidence: 0.96)], footer: []), stable: true))
        send(.capturing)
        send(.recognized(different))
        #expect(received.count == 3)
        #expect(received.last?.1 == different.evidence)
        #expect(Set(received.map { $0.0 }).count == 3)
    }
}

extension CameraModelTests {
    @Test func aLessCertainRepeatStillNeedsReview() async throws {
        let source = CameraDouble()
        var received: [CardEvidence] = []
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { _, evidence, _ in
            received.append(evidence)
        }
        await model.start()
        let send = try #require(source.callbacks.last)
        let footer = reading.footer + [.init(text: "R 0042", confidence: 0.99)]
        let first = CameraText(title: reading.title, footer: footer)
        let low = CameraText(title: [.init(text: "River Gate", confidence: 0.50)], footer: footer)
        for text in [first, low, reading] {
            send(.capturing)
            send(.recognized(text))
        }
        #expect(received == [first.evidence, low.evidence, reading.evidence])
    }
}

extension CameraModelTests {
    @Test(arguments: [false, true])
    func aHeldCardCannotFileAgainWhenOCREvidenceImprovesAfterReview(deferPartial: Bool) async throws {
        let source = CameraDouble()
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        var confirmations = 0
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        ) { confirmations += 1 }
        await session.prepare()
        var receipt: Task<Void, Never>?
        let camera = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { id, evidence, trigger in
            receipt = Task { await session.accept(evidence, captureID: id, trigger: trigger) }
        }
        let footer = reading.footer + [.init(text: "R 0042", confidence: 0.98)]
        let exact = CameraText(title: reading.title, footer: footer)
        let typo = CameraText(title: [.init(text: "Rlver Gate", confidence: 0.94)], footer: footer)
        await camera.start()
        let send = try #require(source.callbacks.last)
        if deferPartial {
            send(.capturing)
            send(.recognized(exact))
            await receipt?.value
            #expect(session.count == 1)
        }
        for _ in 0..<3 { send(.live(typo, stable: true)) }
        send(.capturing)
        send(.recognized(CameraText(title: [], footer: footer)))
        await receipt?.value
        try #require(session.review?.candidates.first?.id == catalog.river.id)
        camera.stop()
        if deferPartial {
            await session.deferChoice()
        } else {
            await session.choosePrinting(catalog.river.id)
        }
        let original = try #require(session.recent.first)
        #expect(session.count == 1)
        await camera.start()
        let resume = try #require(source.callbacks.last)
        for _ in 0..<3 { resume(.live(exact, stable: true)) }
        resume(.capturing)
        resume(.recognized(exact))
        await receipt?.value
        #expect(session.canScan)
        #expect(session.count == 1)
        #expect(session.unresolvedCount == (deferPartial ? 1 : 0))
        #expect(confirmations == 1)
        let once = try await store.copies(of: nil, includeDeleted: true)
        #expect(once.map(\.id) == [original.id])

        camera.shutter()
        resume(.capturing)
        resume(.recognized(exact))
        await receipt?.value
        #expect(session.count == 2)
        #expect(confirmations == 2)
        let intentional = try await store.copies(of: nil, includeDeleted: true)
        #expect(Set(intentional.map(\.id)).count == 2)
        #expect(intentional.allSatisfy { $0.printingID == catalog.river.id })
    }

    @Test func aChangedCopyrightYearMustReachTheResolverEvenForTheSameSetAndNumber() async throws {
        let source = CameraDouble()
        var evidence: [CardEvidence] = []
        let camera = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { _, input, _ in
            evidence.append(input)
        }
        await camera.start()
        let send = try #require(source.callbacks.last)
        for year in [2026, 1999] {
            let footer = reading.footer + [
                .init(text: "R 0042", confidence: 0.97), .init(text: "© \(year)", confidence: 0.94)
            ]
            send(.capturing)
            send(.recognized(CameraText(title: reading.title, footer: footer)))
        }
        #expect(evidence.compactMap(\.copyrightYear.value) == [2026, 1999])
        let catalog = SessionCatalog(riverYear: 2026)
        let resolver = PrintingResolver(catalog: catalog)
        let first = try #require(evidence.first)
        let initial = try await resolver.recognize(first)
        #expect(initial == .ready(catalog.river, .nonfoil))
        let last = try #require(evidence.last)
        let decision = try await resolver.recognize(last)
        #expect(decision.reviewDetails?.reason == .conflictingEvidence)
    }
}

extension CameraModelTests {
    @Test(arguments: [false, true])
    func anExplicitSearchAndMatchingYearCannotAutoFileTheHeldCardTwice(yearFirst: Bool) async throws {
        let source = CameraDouble()
        let store = try AppDatabase()
        let catalog = SessionCatalog(riverYear: 2026)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        await session.prepare()
        var receipt: Task<Void, Never>?
        let camera = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) { id, evidence, trigger in
            receipt = Task { await session.accept(evidence, captureID: id, trigger: trigger) }
        }
        await camera.start()
        camera.stop()
        await session.manualSelection().choose(catalog.river)
        let original = try #require(session.recent.first?.id)
        await camera.start()
        let send = try #require(source.callbacks.last)
        let footer = reading.footer + [.init(text: "R 0042", confidence: 0.97)]
        let dated = CameraText(title: reading.title, footer: footer + [.init(text: "© 2026", confidence: 0.96)])
        let plain = CameraText(title: reading.title, footer: footer)
        for text in (yearFirst ? [dated, plain] : [plain, dated]) {
            for _ in 0..<3 { send(.live(text, stable: true)) }
            send(.capturing)
            send(.recognized(text))
            await receipt?.value
            #expect(session.recent.map(\.id) == [original])
            #expect(session.canScan)
        }

        let conflict = CameraText(title: reading.title, footer: footer + [.init(text: "© 1999", confidence: 0.97)])
        send(.capturing)
        send(.recognized(conflict))
        await receipt?.value
        #expect(session.review?.reason == .conflictingEvidence)
        #expect(session.count == 1)
        await session.deferChoice()
        camera.shutter()
        send(.recognized(dated))
        await receipt?.value
        #expect(session.count == 2)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(copies.map(\.id)).count == 2)
        #expect(copies.allSatisfy { $0.printingID == catalog.river.id })
    }
}

extension CameraModelTests {
    @Test(arguments: [0.93, 0.84], [false, true])
    func clearerFramesCannotFileTheFirstDeferredCardBeforeItsReview(
        setConfidence: Double, misreadTitle: Bool
    ) async throws {
        let source = CameraDouble()
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        var confirmations = 0
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        ) { confirmations += 1 }
        await session.prepare()
        var receipt: Task<Void, Never>?
        let camera = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source) {
            id, evidence, trigger in
            receipt = Task { await session.accept(evidence, captureID: id, trigger: trigger) }
        }
        let footer = reading.footer + [.init(text: "R 0042", confidence: 0.98)]
        let initialFooter: [CameraText.Line] = [
            .init(text: "TST • EN", confidence: setConfidence), .init(text: "R 0042", confidence: 0.98)
        ]
        let typo = CameraText(title: [.init(text: "Rlver Gate", confidence: 0.97)], footer: initialFooter)
        await camera.start()
        let send = try #require(source.callbacks.last)
        for _ in 0..<3 { send(.live(typo, stable: true)) }
        send(.capturing)
        send(.recognized(CameraText(title: misreadTitle ? typo.title : [], footer: initialFooter)))
        let eventID = try #require(camera.captureID)
        await receipt?.value
        try #require(session.review?.candidates.first?.id == catalog.river.id)
        camera.stop()
        await session.deferChoice()
        await camera.start()
        let resume = try #require(source.callbacks.last)
        let clearer = CameraText(title: reading.title, footer: footer)
        for _ in 0..<3 { resume(.live(clearer, stable: true)) }
        resume(.capturing)
        resume(.recognized(clearer))
        await receipt?.value
        #expect(session.canScan)
        #expect(session.count == 0)
        #expect(confirmations == 0)
        #expect(session.unresolvedCount == 1)
        let before = try await store.copies(of: nil, includeDeleted: true)
        #expect(before.isEmpty)

        await session.end()
        session.reviewNext()
        await session.choosePrinting(catalog.river.id)
        #expect(session.unresolvedCount == 0)
        #expect(session.count == 1)
        #expect(confirmations == 1)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.map(\.id) == [eventID])
        #expect(copies.first?.printingID == catalog.river.id)
    }
}

extension CameraModelTests {
    @Test func aSecondPrintingWithTheSameTitleCanReachTheSessionAfterDeferral() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        await session.prepare()
        var gate = CaptureGate()
        let first = CameraText(
            title: [.init(text: "River Gate", confidence: 0.80)],
            footer: reading.footer + [.init(text: "R 0042", confidence: 0.98)]
        )
        let other = CameraText(
            title: reading.title,
            footer: [.init(text: "MST • EN", confidence: 0.97), .init(text: "R 0012", confidence: 0.99)]
        )
        let deferred = UUID()
        let next = UUID()
        for _ in 0..<2 { #expect(gate.observe(first, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(first, focusStable: true, exposureStable: true) == true)
        gate.finish(still: first)
        await session.accept(first.evidence, captureID: deferred, trigger: .automatic)
        try #require(session.review?.reason == .lowConfidence)
        gate.suspend()
        await session.deferChoice()
        for _ in 0..<2 { #expect(gate.observe(other, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(other, focusStable: true, exposureStable: true) == true)
        gate.finish(still: other)
        await session.accept(other.evidence, captureID: next, trigger: .automatic)
        #expect(session.unresolvedCount == 1)
        #expect(session.count == 1)
        #expect(session.recent.first?.printing == catalog.older)
        #expect(session.recent.first?.id == next)
        for _ in 0..<4 { #expect(gate.observe(other, focusStable: true, exposureStable: true) == false) }
        await session.end()
        session.reviewNext()
        await session.choosePrinting(catalog.river.id)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.count == 2)
        #expect(copies.first { $0.id == deferred }?.printingID == catalog.river.id)
        #expect(copies.first { $0.id == next }?.printingID == catalog.older.id)
    }

    @Test func rearmingAHeldTitleRequiresThreeStableMatchingChangesToAReliableFooter() {
        var gate = CaptureGate()
        func frame(_ number: String, confidence: Double = 0.98) -> CameraText {
            CameraText(title: reading.title, footer: reading.footer + [.init(text: number, confidence: confidence)])
        }
        let original = frame("R 0042")
        let changed = frame("R 0043")
        let lowConfidence = frame("R 0043", confidence: 0.84)
        let conflicting = CameraText(title: reading.title, footer: changed.footer + [.init(text: "R 0044", confidence: 1)])
        #expect(gate.manual() == true)
        gate.finish(still: original)
        gate.suspend()
        for candidate in [original, lowConfidence, conflicting, reading] {
            for _ in 0..<4 { #expect(gate.observe(candidate, focusStable: true, exposureStable: true) == false) }
        }
        for _ in 0..<2 { #expect(gate.observe(changed, focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe(changed, focusStable: false, exposureStable: true) == false)
        for _ in 0..<2 { #expect(gate.observe(changed, focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe(frame("R 0044"), focusStable: true, exposureStable: true) == false)
        for _ in 0..<2 { #expect(gate.observe(changed, focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe(changed, focusStable: true, exposureStable: true, revision: 2) == false)
        #expect(gate.observe(changed, focusStable: true, exposureStable: true, revision: 2) == false)
        #expect(gate.observe(changed, focusStable: true, exposureStable: true, revision: 2) == true)
        // The still corrects a repeated live footer typo. Keep both observations protected.
        gate.finish(still: original)
        gate.suspend()
        for reading in [changed, original] {
            for _ in 0..<4 { #expect(gate.observe(reading, focusStable: true, exposureStable: true) == false) }
        }
        #expect(gate.manual() == true)
        gate.finish(still: lowConfidence)
        for _ in 0..<4 { #expect(gate.observe(original, focusStable: true, exposureStable: true) == false) }
        #expect(gate.manual() == true)
    }
}

extension CameraModelTests {
    @Test(arguments: ["unstable", "one", "two"], [false, true])
    func firstShutterCannotLockOutAnUncapturedLiveCard(prior: String, sameTitle: Bool) throws {
        let river = CameraText(
            title: reading.title, footer: reading.footer + [.init(text: "R 0042", confidence: 0.98)]
        )
        let captured = CameraText(
            title: sameTitle ? reading.title : [.init(text: "Green Glade", confidence: 0.99)],
            footer: reading.footer + [.init(text: "R 0091", confidence: 0.98)]
        )
        var gate = CaptureGate()
        for _ in 0..<(prior == "two" ? 2 : 1) {
            #expect(gate.observe(river, focusStable: prior != "unstable", exposureStable: true) == false)
        }
        try #require(gate.manual() == true)
        gate.finish(still: captured)
        gate.suspend()
        for _ in 0..<4 { #expect(gate.observe(captured, focusStable: true, exposureStable: true) == false) }
        for _ in 0..<2 { #expect(gate.observe(river, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(river, focusStable: true, exposureStable: true) == true)
        gate.finish(still: river)
        for _ in 0..<4 { #expect(gate.observe(river, focusStable: true, exposureStable: true) == false) }
    }

    @Test(arguments: [false, true])
    func displayAfterShutterCannotLabelThePreviousLiveCardAsTheNewPrinting(sameTitle: Bool) async throws {
        let source = CameraDouble()
        let model = ScanCameraModel(permission: AccessResult(access: .authorized), camera: source)
        await model.start()
        let send = try #require(source.callbacks.first)
        let river = CameraText(
            title: reading.title, footer: reading.footer + [.init(text: "R 0042", confidence: 0.98)]
        )
        let captured = CameraText(
            title: sameTitle ? reading.title : [.init(text: "Green Glade", confidence: 0.99)],
            footer: reading.footer + [.init(text: "R 0091", confidence: 0.98)]
        )
        send(.live(river, stable: true))
        model.shutter()
        send(.capturing)
        send(.recognized(captured))
        try #require(model.still == captured)
        send(.live(captured, stable: true))
        #expect(model.still == captured)
        send(.live(river, stable: true))
        send(.live(river, stable: true))
        #expect(model.still == nil)
        #expect(model.captureID == nil)
        #expect(model.live == river)
        #expect(model.canShoot)
    }

    @Test func shutterRetainsALiveSpellingWhenItsFooterAgreesWithTheStill() throws {
        let footer = reading.footer + [CameraText.Line(text: "R 0042", confidence: 0.98)]
        let typo = CameraText(title: [.init(text: "Rlver Gate", confidence: 0.91)], footer: footer)
        let corrected = CameraText(title: reading.title, footer: footer)
        var gate = CaptureGate()
        #expect(gate.observe(typo, focusStable: true, exposureStable: true) == false)
        try #require(gate.manual() == true)
        gate.finish(still: corrected)
        gate.suspend()
        for frame in [typo, corrected] {
            for _ in 0..<4 { #expect(gate.observe(frame, focusStable: true, exposureStable: true) == false) }
        }
    }
}
