import Foundation
import GRDB
import Testing
@testable import Bowerkeep

/// Scripted printings, with the production parser, resolver and in-memory inventory.
struct SessionCatalog: PrintingCatalog {
    let river: CardPrinting
    let glade = CardPrinting.fixture(name: "Green Glade", number: "91", finishes: [.nonfoil, .foil, .etched])
    let other = CardPrinting.fixture(name: "River Gate", setCode: "RIV", number: "9", finishes: [.foil])
    let older = CardPrinting.fixture(name: "River Gate", setCode: "MST", number: "12", finishes: [.nonfoil])

    init(riverYear: Int? = nil) {
        var card = CardPrinting.fixture(name: "River Gate", number: "42", finishes: [.nonfoil])
        card.releaseYear = riverYear
        river = card
    }

    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult {
        let cards = [river, glade, other, older]
        return CatalogResult(printings: cards.filter {
            $0.setCode == setCode && $0.collectorNumber == collectorNumber
        }, isStale: false)
    }

    func fuzzy(name: String) async throws -> CatalogResult {
        CatalogResult(printings: name == river.name ? [river, other] : [], isStale: false)
    }

    func allPrintings(of printing: CardPrinting) async throws -> CatalogResult {
        CatalogResult(printings: [river, other, older], isStale: false)
    }

    func batch(ids: [UUID]) async throws -> CatalogResult {
        Issue.record("Resolving the printing must not batch unrelated cards")
        return CatalogResult(printings: [], isStale: false)
    }
}

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct ScanSessionTests {
    private let catalog = SessionCatalog()

    private func reading(_ card: CardPrinting, footer: Bool = true, confidence: Double = 0.96) -> CardEvidence {
        var lines = [OCRLine(.title, card.name, confidence: confidence)]
        if footer {
            lines.append(OCRLine(.footer, "R 00" + card.collectorNumber, confidence: 0.95))
            lines.append(OCRLine(.footer, card.setCode + " • EN", confidence: 0.99))
        }
        return CardTextParser.parse(lines)
    }

    private func scanner(_ store: AppDatabase, confirm: @escaping @MainActor () -> Void = {}) -> ScanSessionModel {
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        return ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog),
            valuation: service.valuation, confirm: confirm
        )
    }

    @Test func recentAndUndoDistinguishEditionsOnlyWhenTheirSpokenLabelsCollide() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        let first = CardPrinting.fixture(name: "Quiet Arch", setCode: "WLD", number: "74", finishes: [.nonfoil])
        let second = CardPrinting.fixture(name: first.name, setCode: "WLD", number: "74", finishes: [.nonfoil])
        let common = "Quiet Arch, WLD · 74 · EN, Non-foil"
        await model.prepare()
        await model.selectManually(first)
        await model.selectManually(first)
        #expect(model.recent.map(\.spokenPrinting) == [common, common])
        await model.selectManually(second)
        let latest = try #require(model.recent.first)
        #expect(latest.printing.id == second.id)
        #expect(latest.spokenPrinting == "\(common), \(second.confirmedEdition)")
        #expect(model.recent.last?.spokenPrinting == "\(common), \(first.confirmedEdition)")
        await model.undo(expected: latest.id)
        #expect(model.recent.map(\.spokenPrinting) == [common, common])

        // A colliding edition still matters after it scrolls out of the recent three.
        for _ in 0..<3 { await model.selectManually(catalog.river) }
        await model.selectManually(second)
        #expect(model.recent.first?.spokenPrinting == "\(common), \(second.confirmedEdition)")
        await model.end()
        model.scanAgain()
        await model.selectManually(second)
        #expect(model.recent.map(\.spokenPrinting) == [common])
    }

    @Test func repeatingACallbackNeverDuplicatesACopyAndManualRecaptureGetsANewIdentity() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        var confirmations = 0
        let model = scanner(store) { confirmations += 1 }
        await model.prepare()
        #expect(model.destination == .collection)
        #expect(model.condition == .nearMint)
        let id = UUID()
        let exact = reading(catalog.river)
        await model.accept(exact, captureID: id)
        await model.accept(exact, captureID: id)
        #expect(model.count == 1)
        #expect(model.canScan)
        #expect(model.canUndo)
        #expect(confirmations == 1)
        let original = try #require(model.recent.first)
        #expect(original.printing == catalog.river)
        #expect(original.copy.location == .collection)
        #expect(original.copy.condition == .nearMint)
        for _ in 0..<3 { await model.accept(exact, captureID: UUID()) }
        await model.accept(exact, captureID: id)
        #expect(model.count == 4)
        #expect(confirmations == 4)
        #expect(model.recent.count == 3)
        #expect(!model.recent.contains { $0.copy.id == original.copy.id })
        let latest = try #require(model.recent.first)
        let live = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(live.map(\.id)).count == 4)
        #expect(live.allSatisfy { $0.printingID == catalog.river.id && $0.finish == .nonfoil })
        await model.undo()
        #expect(!model.canUndo)
        #expect(model.count == 3)
        #expect(model.recent.last?.copy == original.copy)
        await model.undo()
        let history = try await store.copies(of: nil, includeDeleted: true)
        #expect(history.count == 4)
        #expect(history.filter { $0.sync.deletedAt != nil }.map(\.id) == [latest.copy.id])
        #expect(confirmations == 4)
        await model.end()
        #expect(model.showingSummary)
        #expect(!model.canScan)
        await model.accept(exact, captureID: UUID())
        #expect(model.count == 3)
        let outcomes = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT outcome FROM recognitionEvents ORDER BY outcome")
        }
        #expect(outcomes == ["automatic", "automatic", "automatic", "cancelled"])
        let sessions = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM scanSessions WHERE endedAt >= startedAt")
        }
        #expect(sessions == 1)
        model.scanAgain()
        #expect(model.canScan)
        #expect(!model.canUndo)
        #expect(model.count == 0)
        #expect(model.unresolvedCount == 0)
        #expect(model.recent.isEmpty)
        let remaining = try await store.copies(of: nil, includeDeleted: false)
        #expect(remaining.count == 3)
    }

    @Test func destinationAndConditionAreBoundToTheSessionAndADeletedDeckNeverFallsBackSilently() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let model = scanner(store)
        await model.prepare()
        #expect(model.decks == [deck])
        model.configure(destination: .deck(deck.id), condition: .played)
        await model.accept(reading(catalog.river), captureID: UUID())
        model.configure(destination: .collection, condition: .damaged)
        #expect(model.destination == .deck(deck.id))
        #expect(model.condition == .played)
        let first = try #require(model.recent.first)
        #expect(first.copy.location == .deck(deck.id))
        #expect(first.copy.condition == .played)
        try await store.deleteDeck(deck.id)
        await model.accept(reading(catalog.river), captureID: UUID())
        #expect(model.count == 1)
        #expect(model.message != nil)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.count == 1)
        #expect(copies.first?.id == first.copy.id)
        #expect(copies.first?.location == .collection)
        await model.undo()
        let retained = try await store.copies(of: nil, includeDeleted: false)
        #expect(retained == copies)
        #expect(model.message != nil)
    }

    @Test func anAmbiguousCaptureRequiresAnExplicitCandidateAndCanExpandToAllEditions() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let evidence = reading(catalog.river, footer: false)
        await model.accept(evidence, captureID: UUID())
        #expect(!model.canScan)
        #expect(model.review?.reason == .missingEvidence)
        #expect(model.review?.candidates.count == 2)
        #expect(model.count == 0)
        await model.choosePrinting(catalog.older.id)
        #expect(model.count == 0)
        #expect(model.review != nil)
        await model.viewAllPrintings(of: catalog.river.id)
        #expect(model.review?.reason == .manual)
        #expect(model.review?.candidates.count == 3)
        #expect(model.count == 0)
        await model.choosePrinting(catalog.older.id)
        await model.choosePrinting(catalog.older.id)
        #expect(model.canScan)
        #expect(model.review == nil)
        #expect(model.count == 1)
        #expect(model.recent.first?.printing == catalog.older)
        #expect(model.unresolvedCount == 0)
        await model.accept(reading(catalog.river, confidence: 0.84), captureID: UUID())
        #expect(model.review?.reason == .lowConfidence)
        #expect(model.count == 1)
        await model.choosePrinting(catalog.river.id)
        #expect(model.count == 2)
        let all = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(all.map(\.printingID)) == [catalog.older.id, catalog.river.id])
    }

    @Test func selectingOrDeferringAFinishResumesAndTheSummaryCanReopenAnUnresolvedCard() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        await model.accept(reading(catalog.glade), captureID: UUID())
        #expect(!model.canScan)
        #expect(model.finishPrinting == catalog.glade)
        #expect(model.finishes == [.nonfoil, .foil, .etched])
        #expect(model.count == 0)
        await model.deferChoice()
        #expect(model.canScan)
        #expect(model.unresolvedCount == 1)
        #expect(model.count == 0)
        await model.accept(reading(catalog.glade), captureID: UUID())
        await model.chooseFinish(.etched)
        await model.chooseFinish(.foil)
        #expect(model.recent.first?.copy.finish == .etched)
        #expect(model.count == 1)
        #expect(model.canScan)
        await model.accept(reading(catalog.river, footer: false), captureID: UUID())
        await model.deferChoice()
        #expect(model.canScan)
        #expect(model.unresolvedCount == 2)
        await model.end()
        #expect(model.showingSummary)
        model.reviewNext()
        #expect(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.foil)
        #expect(model.showingSummary)
        #expect(model.unresolvedCount == 1)
        #expect(model.count == 2)
        model.reviewNext()
        #expect(model.review?.reason == .missingEvidence)
        await model.deferChoice()
        #expect(model.unresolvedCount == 1)
        #expect(model.showingSummary)
        model.reviewNext()
        await model.choosePrinting(catalog.other.id)
        #expect(model.unresolvedCount == 0)
        #expect(model.count == 3)
        #expect(model.showingSummary)
        let all = try await store.copies(of: nil, includeDeleted: false)
        #expect(all.count == 3)
        #expect(Set(all.map(\.finish)) == [.foil, .etched])
        let events = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT outcome FROM recognitionEvents")
        }
        #expect(events.count == 3)
        #expect(events.allSatisfy { $0 == "reviewed" })
    }

    @Test func aManualSelectionAlsoRequiresAnAvailableFinishAndNeverInheritsThePreviousOne() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        await model.selectManually(catalog.glade)
        #expect(model.count == 0)
        #expect(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.foil)
        #expect(model.count == 1)
        await model.selectManually(catalog.river)
        #expect(model.count == 2)
        #expect(model.recent.map(\.copy.finish) == [.nonfoil, .foil])
        #expect(model.canScan)
        #expect(model.unresolvedCount == 0)
    }

    @Test func anEventFailureRollsBackInventoryAndCannotProduceAFalseConfirmation() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store) { Issue.record("Confirmed a failed add") }
        await model.prepare()
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockRecognition BEFORE INSERT ON recognitionEvents
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.accept(reading(catalog.river), captureID: UUID())
        #expect(model.count == 0)
        #expect(!model.canUndo)
        #expect(model.message != nil)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
        let count = try await queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM scanSessions") }
        #expect(count == 0)
    }

    @Test func highValueUsesTheActualFinishAtTheInclusivePerCopyThresholdAndUndoRemovesIt() async throws {
        let store = try AppDatabase()
        let date = Date.now
        let card = catalog.glade
        try await store.cachePrintings([card], alias: nil, at: date, prices: [
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 1_999, retrievedAt: date, source: "Fixture"),
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 2_000, retrievedAt: date, source: "Fixture"),
            PriceRecord(printingID: card.id, finish: .etched, usdMinorUnits: nil, retrievedAt: date, source: "Fixture")
        ])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Sample"))
        let model = scanner(store)
        await model.prepare()
        for finish in [CardFinish.nonfoil, .etched, .nonfoil, .foil] {
            await model.accept(reading(card), captureID: UUID())
            #expect(model.value(for: card, finish: .etched)?.audMinorUnits == nil)
            #expect(model.value(for: card, finish: .foil)?.audMinorUnits == 2_000)
            await model.chooseFinish(finish)
        }
        #expect(model.count == 4)
        #expect(model.highValue.map(\.copy.finish) == [.foil])
        await model.undo()
        #expect(model.highValue.isEmpty)
        await model.accept(reading(card), captureID: UUID())
        await model.chooseFinish(.foil)
        await model.end()
        #expect(model.count == 4)
        #expect(model.highValue.map(\.copy.finish) == [.foil])
        #expect(model.unresolvedCount == 0)
    }

    @Test func anInterruptedUndoIsAtomicAndCanBeRetriedWithoutDeletingAnotherCopy() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        await model.accept(reading(catalog.river), captureID: UUID())
        await model.accept(reading(catalog.river), captureID: UUID())
        let latest = try #require(model.recent.first)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockUndo BEFORE UPDATE ON recognitionEvents
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.undo()
        #expect(model.message != nil)
        #expect(model.count == 2)
        #expect(model.canUndo)
        let stillFiled = try await store.copies(of: nil, includeDeleted: false)
        #expect(stillFiled.count == 2)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER blockUndo") }
        await model.undo()
        #expect(model.count == 1)
        #expect(model.failedUndos.isEmpty)
        let saved = try await store.copies(of: nil, includeDeleted: false)
        #expect(saved == stillFiled.filter { $0.id != latest.copy.id })
    }

    @Test func aChoiceCannotChangeAnUnrelatedPrintingAndAReviewWithoutResultsSupportsManualSearch() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        await model.accept(CardEvidence(face: .front), captureID: UUID())
        #expect(model.review?.candidates.isEmpty == true)
        await model.choosePrinting(catalog.glade.id)
        #expect(model.count == 0)
        await model.selectManually(catalog.glade)
        #expect(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.nonfoil)
        #expect(model.count == 1)
        #expect(model.unresolvedCount == 0)
        #expect(model.canScan)
        let saved = try await store.copies(of: nil, includeDeleted: false)
        #expect(saved.map(\.printingID) == [catalog.glade.id])
    }

    @Test func aSheetOrTabRestartMustNotAutoCaptureTheCardStillInTheGuide() {
        var gate = CaptureGate()
        for _ in 0..<2 { #expect(gate.observe("Glade", focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe("Glade", focusStable: true, exposureStable: true) == true)
        gate.finish(title: "Green Glade")
        gate.suspend()
        for title in ["Glade", "Green Glade"] {
            for _ in 0..<4 { #expect(gate.observe(title, focusStable: true, exposureStable: true) == false) }
        }
        #expect(gate.manual() == true)
        gate.finish(title: "Green Glade")
        #expect(gate.observe("River Gate", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("River Gate", focusStable: true, exposureStable: true) == false)
        gate.suspend()
        #expect(gate.observe("River Gate", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("River Gate", focusStable: true, exposureStable: true) == false)
        #expect(gate.observe("River Gate", focusStable: true, exposureStable: true) == true)
    }
}
/// Hold one response at a deterministic point while later still callbacks arrive.
private actor HeldRecognition: PrintingRecognizing {
    let catalog: SessionCatalog
    private let started = AsyncStream<Void>.makeStream()
    private let resume = AsyncStream<Void>.makeStream()
    private(set) var titles: [String] = []

    let holdAt: Int

    init(_ catalog: SessionCatalog, holdAt: Int = 1) {
        self.catalog = catalog
        self.holdAt = holdAt
    }

    func recognize(_ input: CardEvidence) async throws -> PrintingDecision {
        titles.append(input.title.value ?? "")
        if titles.count == holdAt {
            started.continuation.finish()
            for await _ in resume.stream {}
        }
        return try await PrintingResolver(catalog: catalog).recognize(input)
    }

    func viewAllPrintings(of seed: CardPrinting, for evidence: CardEvidence) async throws -> PrintingDecision {
        try await PrintingResolver(catalog: catalog).viewAllPrintings(of: seed, for: evidence)
    }

    func waitForStart() async { for await _ in started.stream {} }
    func release() { resume.continuation.finish() }
}

extension ScanSessionTests {
    @Test func slowResolutionKeepsCaptureOrderAndAChoicePausesTheQueueWithoutDroppingCards() async throws {
        let store = try AppDatabase()
        let resolver = HeldRecognition(catalog)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let model = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation)
        await model.prepare()
        let first = UUID()
        let second = UUID()
        let third = UUID()
        let fourth = UUID()
        let held = Task { await model.accept(reading(catalog.river), captureID: first) }
        await resolver.waitForStart()
        await model.accept(reading(catalog.glade), captureID: second)
        await model.accept(reading(catalog.river), captureID: third)
        await model.accept(reading(catalog.river), captureID: first)
        await model.end()
        #expect(!model.showingSummary)
        #expect(model.pendingCount == 2)
        #expect(!model.canConfigure)
        await resolver.release()
        await held.value
        #expect(model.count == 1)
        #expect(model.finishPrinting == catalog.glade)
        #expect(model.pendingCount == 1)
        await model.accept(reading(catalog.river), captureID: fourth)
        #expect(model.pendingCount == 2)
        await model.chooseFinish(.foil)
        #expect(model.count == 4)
        #expect(model.pendingCount == 0)
        #expect(model.recent.map(\.id) == [fourth, third, second])
        let titles = await resolver.titles
        #expect(titles == ["River Gate", "Green Glade", "River Gate", "River Gate"])
        await model.undo()
        let live = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(live.map(\.id)) == [first, second, third])
    }

    @Test func aWriteFailureWhileDeferringCanBeDismissedWithoutFilingTheCardOrBlockingScanning() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockUnresolved BEFORE INSERT ON recognitionEvents WHEN new.outcome = 'unresolved'
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.accept(reading(catalog.glade), captureID: UUID())
        await model.deferChoice()
        #expect(!model.canScan)
        #expect(model.message != nil)
        #expect(model.unresolvedCount == 0)
        await model.discardChoice()
        #expect(model.canScan)
        #expect(model.message == nil)
        await model.accept(reading(catalog.river), captureID: UUID())
        #expect(model.count == 1)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.map(\.printingID) == [catalog.river.id])
    }

    @Test func aDeferAndALaterCorrectionKeepOneStableEventWithoutStoringOCRText() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        let capture = UUID()
        let evidence = CardTextParser.parse([OCRLine(.title, "Invented title marker", confidence: 0.91)])
        await model.accept(evidence, captureID: capture)
        await model.deferChoice()
        await model.end()
        model.reviewNext()
        await model.selectManually(catalog.river)
        let result = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM recognitionEvents").map { row in
                let id: UUID = try row.decode(forColumn: "id")
                let revision: Int64 = try row.decode(forColumn: "revision")
                let outcome: String = try row.decode(forColumn: "outcome")
                let candidates: String = try row.decode(forColumn: "candidates")
                return (id, revision, outcome, candidates)
            }
        }
        #expect(result.count == 1)
        let event = try #require(result.first)
        #expect(event.0 == capture)
        #expect(event.1 == 2)
        #expect(event.2 == "reviewed")
        #expect(event.3 == "[]")
        #expect(model.recent.first?.id == capture)
    }
}

private actor HeldSessionEnd: ScanRepository {
    private let store: AppDatabase
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()

    init(store: AppDatabase) { self.store = store }

    func decks(includeDeleted: Bool) async throws -> [Deck] {
        try await store.decks(includeDeleted: includeDeleted)
    }

    func fileScan(
        _ printing: CardPrinting, finish: CardFinish, record: ScanRecord, in session: ScanContext
    ) async throws -> OwnedCardCopy {
        try await store.fileScan(printing, finish: finish, record: record, in: session)
    }

    func deferScan(_ record: ScanRecord, in session: ScanContext) async throws {
        try await store.deferScan(record, in: session)
    }

    func undoScan(_ copy: OwnedCardCopy, in sessionID: UUID) async throws {
        try await store.undoScan(copy, in: sessionID)
    }

    func endScan(_ sessionID: UUID, at date: Date) async throws {
        started.continuation.finish()
        for await _ in release.stream {}
        try await store.endScan(sessionID, at: date)
    }

    func waitForStart() async { for await _ in started.stream {} }
    func finish() { release.continuation.finish() }
}

extension ScanSessionTests {
    @Test func aLateCallbackDuringEndCannotLeakIntoTheNextSession() async throws {
        let store = try AppDatabase()
        let slow = HeldSessionEnd(store: store)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let model = ScanSessionModel(
            repository: slow, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation
        )
        await model.prepare()
        await model.accept(reading(catalog.river), captureID: UUID())
        try #require(model.count == 1)
        let closing = Task { await model.end() }
        await slow.waitForStart()
        #expect(!model.canScan)
        await model.accept(reading(catalog.river), captureID: UUID())
        #expect(model.pendingCount == 0)
        await slow.finish()
        await closing.value
        #expect(model.showingSummary)
        model.scanAgain()
        let second = UUID()
        await model.accept(reading(catalog.river), captureID: second)
        #expect(model.recent.map(\.id) == [second])
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == 2)
    }
}

extension ScanSessionTests {
    @Test func interruptingTheNextStillRetainsOnlyTheLastCompletedTitles() {
        var gate = CaptureGate()
        for _ in 0..<2 { #expect(gate.observe("Quiet PooI", focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe("Quiet PooI", focusStable: true, exposureStable: true) == true)
        gate.finish(title: "Quiet Pool")
        for _ in 0..<2 { #expect(gate.observe("Blue River", focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe("Blue River", focusStable: true, exposureStable: true) == true)
        gate.suspend()
        #expect(!gate.isCapturing)
        for name in ["Quiet PooI", "Quiet Pool"] {
            for _ in 0..<4 { #expect(gate.observe(name, focusStable: true, exposureStable: true) == false) }
        }
        for _ in 0..<2 { #expect(gate.observe("Blue River", focusStable: true, exposureStable: true) == false) }
        #expect(gate.observe("Blue River", focusStable: true, exposureStable: true) == true)
        gate.suspend()
        #expect(gate.manual() == true)
        gate.suspend()
        for _ in 0..<4 { #expect(gate.observe("Quiet Pool", focusStable: true, exposureStable: true) == false) }
    }

    @Test(arguments: [false, true])
    func aQueuedSuccessCannotHideAnEarlierSaveFailure(retry: Bool) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let resolver = HeldRecognition(catalog)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        var confirmations = 0
        let model = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation) {
            confirmations += 1
        }
        await model.prepare()
        let first = UUID()
        let second = UUID()
        let key = first.uuidString.replacingOccurrences(of: "-", with: "")
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockFirst BEFORE INSERT ON recognitionEvents WHEN NEW.id = X'\(key)'
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        let task = Task { await model.accept(reading(catalog.river), captureID: first) }
        await resolver.waitForStart()
        await model.accept(reading(catalog.river), captureID: second)
        await resolver.release()
        await task.value
        #expect(model.count == 0)
        #expect(confirmations == 0)
        #expect(model.needsChoice)
        #expect(model.pendingCount == 1)
        #expect(model.message != nil)
        #expect(model.unsaved?.printing == catalog.river)
        #expect(model.unsaved?.finish == .nonfoil)
        await model.retrySave()
        #expect(model.count == 0)
        #expect(model.pendingCount == 1)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER blockFirst") }
        if retry {
            await model.retrySave()
        } else {
            await model.discardChoice()
        }
        await model.retrySave()
        #expect(model.canScan)
        #expect(model.pendingCount == 0)
        #expect(model.message == nil)
        #expect(model.recent.map(\.id) == (retry ? [second, first] : [second]))
        #expect(confirmations == (retry ? 2 : 1))
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(Set(copies.map(\.id)) == Set(model.recent.map(\.id)))
    }

    @Test func undoRemainsAvailableDuringTheNextLookup() async throws {
        let store = try AppDatabase()
        let resolver = HeldRecognition(catalog)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let model = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation)
        await model.prepare()
        await model.selectManually(catalog.river)
        let first = try #require(model.recent.first)
        let second = UUID()
        let next = Task { await model.accept(reading(catalog.river), captureID: second) }
        await resolver.waitForStart()
        #expect(model.busy)
        #expect(model.canUndo)
        #expect(model.recent.first?.id == first.id)
        await model.undo()
        #expect(model.count == 0)
        #expect(!model.canUndo)
        await model.end()
        #expect(!model.showingSummary)
        await resolver.release()
        await next.value
        #expect(model.recent.map(\.id) == [second])
        await model.undo(expected: first.id)
        #expect(model.recent.map(\.id) == [second])
        #expect(model.canUndo)
        let remaining = try await store.copies(of: nil, includeDeleted: false)
        #expect(remaining.map(\.id) == [second])
        await model.undo()
        #expect(model.count == 0)
    }

    @Test func onlyAStillDeliveredToTheSessionCanCommitItsCaptureLock() async {
        var events: [String] = []
        let cancelled = CameraRun { _ in events.append("cancelled reading") }
        let delivered = CameraRun { _ in events.append("reading") }
        let reading = CameraText(title: [.init(text: "River Gate", confidence: 0.98)], footer: [])
        cancelled.send(.recognized(reading), onDelivery: { events.append("cancelled lock") })
        cancelled.cancel()
        delivered.send(.recognized(reading), onDelivery: { events.append("lock") })
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(events == ["lock", "reading"])
    }

    @Test func eachFinishDisplaysItsOwnQuoteSourceAndFreshness() async throws {
        let store = try AppDatabase()
        let now = Date.now
        let previous = now.addingTimeInterval(-3 * 86_400)
        let card = catalog.glade
        try await store.cachePrintings([card], alias: nil, at: now, prices: [
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 900, retrievedAt: now, source: "New quote"),
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 2_000, retrievedAt: previous, source: "Earlier quote")
        ])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: now, retrievedAt: now, source: "Example"))
        let model = scanner(store)
        await model.prepare()
        await model.accept(reading(card), captureID: UUID())
        let ordinary = try #require(model.finishQuote(.nonfoil))
        let foil = try #require(model.finishQuote(.foil))
        #expect(ordinary.amount == "A$9.00")
        #expect(!ordinary.highValue)
        #expect(ordinary.source?.contains("New quote") == true)
        #expect(ordinary.source?.contains(now.formatted(date: .abbreviated, time: .shortened)) == true)
        #expect(foil.amount == "A$20.00 · Stale")
        #expect(foil.highValue)
        #expect(foil.source?.contains("Earlier quote") == true)
        #expect(foil.source?.contains(previous.formatted(date: .abbreviated, time: .shortened)) == true)
        #expect(model.finishQuote(.etched)?.source == nil)
        #expect(model.finishQuote(.etched)?.amount == "No price")
    }
}

extension ScanSessionTests {
    @Test(arguments: ["automatic", "finish", "review"])
    func failedUndoCannotOfferARetryOrDiscardAgainstTheNextCard(outcome: String) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let resolver = HeldRecognition(catalog)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let model = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation)
        await model.prepare()
        await model.selectManually(catalog.glade)
        await model.chooseFinish(.etched)
        let first = try #require(model.recent.first)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockUndo BEFORE UPDATE ON recognitionEvents
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        let second = UUID()
        let input = reading(outcome == "finish" ? catalog.glade : catalog.river, footer: outcome != "review")
        let next = Task { await model.accept(input, captureID: second) }
        await resolver.waitForStart()
        await model.undo(expected: first.id)
        #expect(model.message != nil)
        #expect(model.count == 1)
        #expect(model.canUndo)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER blockUndo") }
        await resolver.release()
        await next.value

        #expect(model.message == nil)
        #expect(model.failedUndos.map(\.id) == [first.id])
        await model.undo(expected: first.id)
        await model.discardChoice()
        if outcome == "finish" {
            #expect(model.finishPrinting == catalog.glade)
            await model.chooseFinish(.foil)
        } else if outcome == "review" {
            #expect(model.review != nil)
            await model.choosePrinting(catalog.river.id)
        }
        #expect(model.recent.map(\.id) == [second, first.id])
        let retained = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(retained.map(\.id)) == Set([second, first.id]))
        #expect(model.canUndo)
        await model.end()
        #expect(model.failedUndos.map(\.id) == [first.id])
        model.scanAgain()
        #expect(model.failedUndos.isEmpty)
    }
}

extension ScanSessionTests {
    @Test(arguments: [false, true])
    func aFailedManualSaveFromAnEmptyReviewRetainsExactlyWhatWasChosen(deferUntilEnd: Bool) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        let id = UUID()
        await model.accept(CardEvidence(face: .front), captureID: id)
        #expect(model.review?.candidates.isEmpty == true)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockSave BEFORE INSERT ON copies
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.selectManually(catalog.other)
        #expect(model.count == 0)
        #expect(model.message != nil)
        #expect(model.unsaved?.printing == catalog.other)
        #expect(model.unsaved?.finish == .foil)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER blockSave") }
        if deferUntilEnd {
            await model.deferChoice()
            #expect(model.unresolvedCount == 1)
            await model.end()
            model.reviewNext()
            #expect(model.unsaved?.printing == catalog.other)
            #expect(model.unsaved?.finish == .foil)
        }
        await model.retrySave()
        await model.retrySave()
        #expect(model.recent.map(\.id) == [id])
        #expect(model.unresolvedCount == 0)
        #expect(!model.needsChoice)
        let saved = try await store.copies(of: nil, includeDeleted: true)
        #expect(saved.map(\.printingID) == [catalog.other.id])
        #expect(saved.map(\.finish) == [.foil])
    }
}

extension ScanSessionTests {
    @Test(arguments: ["finish", "choose", "later", "expand"])
    func delayedSheetActionsOnlyApplyToTheReadingOriginallyDisplayed(action: String) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let first = UUID()
        let next = UUID()
        let evidence = action == "finish" ? reading(catalog.glade) : reading(catalog.river, footer: false)
        await model.accept(evidence, captureID: first)
        await model.accept(evidence, captureID: next)
        #expect(model.needsChoice)
        #expect(model.pendingCount == 1)

        // A second tap can arrive after the next card's sheet has already replaced this one.
        let original = model.decisionActions
        if action == "finish" {
            await original.chooseFinish(.foil)
            await original.chooseFinish(.etched)
        } else if action == "choose" {
            await original.choosePrinting(catalog.river.id)
            await original.choosePrinting(catalog.other.id)
        } else {
            await original.deferChoice()
            if action == "later" {
                await original.deferChoice()
            } else {
                await original.viewAllPrintings(of: catalog.river.id)
            }
        }
        let filedFirst = action == "finish" || action == "choose"
        #expect(model.count == (filedFirst ? 1 : 0))
        #expect(model.unresolvedCount == (filedFirst ? 0 : 1))
        #expect(model.pendingCount == 0)
        #expect(model.needsChoice)
        if action == "finish" {
            #expect(model.finishPrinting == catalog.glade)
            await model.chooseFinish(.nonfoil)
        } else {
            #expect(model.review?.candidates.count == 2)
            await model.choosePrinting(catalog.river.id)
        }
        #expect(model.recent.first?.id == next)
        #expect(model.recent.first?.copy.finish == .nonfoil)
        let stored = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(stored.map(\.id)) == (filedFirst ? Set([first, next]) : Set([next])))
    }
}

extension ScanSessionTests {
    @Test func retryingPreparationClearsOnlyTheDestinationReadError() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let deck = try await store.createDeck(named: "Morning mist")
        let model = scanner(store)
        try await queue.write { db in try db.execute(sql: "ALTER TABLE decks RENAME TO unavailableDecks") }
        await model.prepare()
        #expect(!model.prepared)
        #expect(model.message != nil)
        try await queue.write { db in try db.execute(sql: "ALTER TABLE unavailableDecks RENAME TO decks") }
        await model.prepare()
        #expect(model.canConfigure)
        #expect(model.decks == [deck])
        #expect(model.message == nil)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockFile BEFORE INSERT ON copies
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.accept(reading(catalog.river), captureID: UUID())
        let saveError = try #require(model.message)
        await model.prepare()
        #expect(model.message == saveError)
        #expect(model.unsaved?.printing == catalog.river)
    }

    @Test(arguments: ["idle", "review", "queued"])
    func anOldManualSearchCannotChooseTwiceOrAnswerTheNextReview(_ scenario: String) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let first = UUID()
        let second = UUID()
        if scenario != "idle" {
            await model.accept(CardEvidence(face: .front), captureID: first)
            try #require(model.review?.candidates.isEmpty == true)
        }
        if scenario == "queued" { await model.accept(CardEvidence(face: .front), captureID: second) }
        let choose = model.manualSelection().choose
        await choose(catalog.river)
        await choose(catalog.older)
        #expect(model.count == 1)
        #expect(model.recent.map(\.printing) == [catalog.river])
        if scenario != "idle" { #expect(model.recent.first?.id == first) }
        if scenario == "queued" {
            #expect(model.review?.candidates.isEmpty == true)
            await model.selectManually(catalog.other)
            #expect(model.recent.first?.id == second)
            #expect(model.recent.first?.printing == catalog.other)
        }
        let saved = try await store.copies(of: nil, includeDeleted: false)
        #expect(saved.count == (scenario == "queued" ? 2 : 1))
        #expect(!saved.contains { $0.printingID == catalog.older.id })
    }
}

extension ScanSessionTests {
    @Test func aDismissedSearchAndASearchFromAnEarlierSessionCannotFileACopy() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let closed = model.manualSelection()
        closed.cancel()
        await closed.choose(catalog.river)
        let old = model.manualSelection()
        await model.end()
        model.scanAgain()
        await old.choose(catalog.older)
        let idle = model.manualSelection()
        let event = UUID()
        await model.accept(CardEvidence(face: .front), captureID: event)
        await idle.choose(catalog.river)
        #expect(model.review != nil)
        #expect(model.count == 0)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
        await model.manualSelection().choose(catalog.other)
        #expect(model.recent.first?.id == event)
        #expect(model.recent.first?.printing == catalog.other)
    }
}

extension ScanSessionTests {
    @Test func theSummaryCannotMistakeADuplicateDeckForAnotherDeckOrLooseCollection() async throws {
        let store = try AppDatabase()
        var decks: [Deck] = []
        for name in ["Collection", "Morning mist", "Morning mist", "Morning mist (deck 1)"] {
            decks.append(try await store.createDeck(named: name))
        }
        let model = scanner(store)
        await model.prepare()
        var labels: Set<String> = [model.destinationName]
        for deck in decks {
            model.configure(destination: .deck(deck.id), condition: .played)
            let name = model.destinationName
            #expect(!name.isEmpty)
            #expect(name.contains(deck.name))
            #expect(!labels.contains(name))
            labels.insert(name)
            await model.selectManually(catalog.river)
            await model.end()
            #expect(model.showingSummary)
            #expect(model.destinationName == name)
            #expect(model.recent.first?.copy.location == .deck(deck.id))
            model.scanAgain()
        }
        #expect(labels.count == decks.count + 1)
    }
}

extension ScanSessionTests {
    @Test func manualReviewLeavesUndoAvailableWhileTheNextQueuedCardIsStillResolving() async throws {
        let store = try AppDatabase()
        let resolver = HeldRecognition(catalog, holdAt: 2)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let model = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation)
        await model.prepare()
        await model.accept(CardEvidence(face: .front), captureID: UUID())
        let search = model.manualSelection()
        #expect(model.manualSearch === search)
        await model.accept(reading(catalog.glade), captureID: UUID())
        let selection = Task { await search.choose(catalog.river) }
        await resolver.waitForStart()
        #expect(model.manualSearch == nil)
        #expect(model.count == 1)
        #expect(!model.needsChoice)
        #expect(model.canUndo)
        await model.undo()
        #expect(model.count == 0)
        await resolver.release()
        await selection.value
        #expect(model.finishPrinting == catalog.glade)
        let stored = try await store.copies(of: nil, includeDeleted: false)
        #expect(stored.isEmpty)
    }
}

extension ScanSessionTests {
    @Test func aNewSearchInvalidatesThePreviousChoiceEvenForTheSameReview() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let event = UUID()
        await model.accept(CardEvidence(face: .front), captureID: event)
        let earlier = model.manualSelection()
        let replacement = model.manualSelection()
        await earlier.choose(catalog.other)
        earlier.cancel()
        #expect(model.manualSearch === replacement)
        #expect(model.count == 0)
        #expect(model.needsChoice)
        await replacement.choose(catalog.river)
        #expect(model.manualSearch == nil)
        #expect(model.recent.map(\.id) == [event])
        #expect(model.recent.first?.printing == catalog.river)
    }

    @Test func automaticRepeatCannotReopenAFinishOrReverseAnUndo() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let evidence = reading(catalog.glade)
        await model.accept(evidence, captureID: UUID(), trigger: .automatic)
        try #require(model.finishPrinting == catalog.glade)
        await model.accept(evidence, captureID: UUID(), trigger: .automatic)
        await model.chooseFinish(.foil)
        #expect(model.canScan)
        #expect(model.count == 1)
        #expect(model.canUndo)
        await model.undo()
        await model.accept(evidence, captureID: UUID(), trigger: .automatic)
        #expect(model.canScan)
        #expect(model.count == 0)
        await model.end()
        model.scanAgain()
        await model.accept(evidence, captureID: UUID(), trigger: .automatic)
        #expect(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.etched)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.map(\.finish) == [.etched])
    }
}

extension ScanSessionTests {
    @Test(arguments: [false, true])
    func aDeferredFinishDoesNotReopenUntilTheUserRecapturesOrChangesCards(explicit: Bool) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let first = reading(catalog.glade)
        await model.accept(first, captureID: UUID(), trigger: .automatic)
        try #require(model.finishPrinting == catalog.glade)
        await model.deferChoice()
        await model.accept(first, captureID: UUID(), trigger: .automatic)
        #expect(model.canScan)
        #expect(!model.needsChoice)
        #expect(model.count == 0)
        #expect(model.unresolvedCount == 1)

        let next = UUID()
        if explicit {
            await model.accept(first, captureID: next, trigger: .shutter)
            #expect(model.finishPrinting == catalog.glade)
            await model.chooseFinish(.etched)
        } else {
            await model.accept(reading(catalog.river), captureID: next, trigger: .automatic)
        }
        #expect(model.canScan)
        #expect(model.count == 1)
        #expect(model.unresolvedCount == 1)
        #expect(model.recent.first?.id == next)
        #expect(model.recent.first?.printing == (explicit ? catalog.glade : catalog.river))
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.map(\.id) == [next])
    }
}

extension ScanSessionTests {
    @Test func anAutomaticRereadCannotOverrideAPrintingCorrectionForTheHeldCard() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let original = UUID()
        await model.accept(reading(catalog.river, footer: false), captureID: original, trigger: .automatic)
        try #require(model.review?.candidates.contains { $0.id == catalog.other.id } == true)
        await model.choosePrinting(catalog.other.id)
        await model.accept(reading(catalog.river), captureID: UUID(), trigger: .automatic)
        #expect(model.canScan)
        #expect(model.recent.map(\.id) == [original])
        #expect(model.recent.first?.printing == catalog.other)
        #expect(model.recent.first?.copy.finish == .foil)
        await model.accept(reading(catalog.glade), captureID: UUID(), trigger: .automatic)
        try #require(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.nonfoil)
        await model.accept(reading(catalog.river), captureID: UUID(), trigger: .automatic)
        #expect(model.recent.map(\.printing) == [catalog.river, catalog.glade, catalog.other])
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == 3)
    }
}

extension ScanSessionTests {
    @Test(arguments: [false, true])
    func anAutomaticReadingCannotRetryADiscardedOrDeferredManualSave(deferSave: Bool) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = scanner(store)
        await model.prepare()
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockSave BEFORE INSERT ON copies
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await model.manualSelection().choose(catalog.river)
        try #require(model.unsaved?.printing.id == catalog.river.id)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER blockSave") }
        if deferSave {
            await model.deferChoice()
        } else {
            await model.discardChoice()
        }
        #expect(model.canScan)
        await model.accept(reading(catalog.river), captureID: UUID(), trigger: .automatic)
        #expect(model.count == 0)
        #expect(model.unresolvedCount == (deferSave ? 1 : 0))
        let before = try await store.copies(of: nil, includeDeleted: true)
        #expect(before.isEmpty)

        // Only an explicit action may now add another copy of the held card.
        let next = UUID()
        await model.accept(reading(catalog.river), captureID: next, trigger: .shutter)
        let saved = try await store.copies(of: nil, includeDeleted: true)
        #expect(saved.map(\.id) == [next])
        #expect(model.recent.map(\.id) == [next])
    }

    @Test(arguments: ["R 0091", "R 0047"], [false, true])
    func aClearButUncorroboratedFooterCannotFileADeferredCardTwice(
        number: String, expand: Bool
    ) async throws {
        let store = try AppDatabase()
        var confirmations = 0
        let model = scanner(store) { confirmations += 1 }
        await model.prepare()
        func frame(_ number: String) -> CameraText {
            CameraText(
                title: [.init(text: "River Gate", confidence: 0.98)],
                footer: [.init(text: "TST • EN", confidence: 0.99), .init(text: number, confidence: 0.98)]
            )
        }
        var gate = CaptureGate()
        let first = frame(number)
        let corrected = frame("R 0042")
        let deferred = UUID()
        for _ in 0..<2 { #expect(gate.observe(first, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(first, focusStable: true, exposureStable: true) == true)
        gate.finish(still: first)
        await model.accept(first.evidence, captureID: deferred, trigger: .automatic)
        // TST 91 is Green Glade. TST 47 has no exact catalogue entry.
        let reason: PrintingReview.Reason = number == "R 0091" ? .conflictingEvidence : .noExactMatch
        try #require(model.review?.reason == reason)
        if expand {
            await model.viewAllPrintings(of: catalog.river.id)
            try #require(model.review?.reason == .manual)
        }
        await model.deferChoice()
        gate.suspend()
        for _ in 0..<2 { #expect(gate.observe(corrected, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(corrected, focusStable: true, exposureStable: true) == true)
        gate.finish(still: corrected)
        await model.accept(corrected.evidence, captureID: UUID(), trigger: .automatic)
        #expect(model.canScan)
        #expect(model.count == 0)
        #expect(model.unresolvedCount == 1)
        #expect(confirmations == 0)
        let before = try await store.copies(of: nil, includeDeleted: true)
        #expect(before.isEmpty)
        await model.end()
        model.reviewNext()
        await model.choosePrinting(catalog.river.id)
        #expect(model.unresolvedCount == 0)
        #expect(confirmations == 1)
        let after = try await store.copies(of: nil, includeDeleted: true)
        #expect(after.map(\.id) == [deferred])
        #expect(after.first?.printingID == catalog.river.id)
    }

    @Test(arguments: ["automatic", "shutter", "incomplete", "manual"])
    func onlyADifferentExactCameraReadingRearmsThePreviousPrinting(intervening: String) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let first = UUID()
        await model.accept(reading(catalog.river), captureID: first, trigger: .automatic)
        try #require(model.count == 1)
        switch intervening {
        case "incomplete":
            await model.accept(CardEvidence(face: .front), captureID: UUID(), trigger: .automatic)
            try #require(model.review?.reason == .missingEvidence)
        case "manual":
            await model.manualSelection().choose(catalog.glade)
            try #require(model.finishPrinting == catalog.glade)
        default:
            let trigger: ScanTrigger = intervening == "automatic" ? .automatic : .shutter
            await model.accept(reading(catalog.glade), captureID: UUID(), trigger: trigger)
            try #require(model.finishPrinting == catalog.glade)
        }
        await model.deferChoice()
        try #require(model.unresolvedCount == 1)
        let next = UUID()
        await model.accept(reading(catalog.river), captureID: next, trigger: .automatic)
        let differentCard = intervening == "automatic" || intervening == "shutter"
        #expect(model.count == (differentCard ? 2 : 1))
        #expect(model.canScan)
        #expect(model.unresolvedCount == 1)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        let expected: Set<UUID> = differentCard ? [first, next] : [first]
        #expect(Set(copies.map(\.id)) == expected)
        #expect(copies.allSatisfy { $0.printingID == catalog.river.id && $0.sync.deletedAt == nil })
        if differentCard {
            await model.undo()
            let remaining = try await store.copies(of: nil, includeDeleted: false)
            #expect(remaining.map(\.id) == [first])
        }
    }

    @Test(arguments: ["manual", "manualSave", "incomplete", "differentCard"])
    func deferredCameraReviewSurvivesUnrelatedDecisions(intervening: String) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let original = UUID()
        let disputed = CardTextParser.parse([
            OCRLine(.title, "River Gate", confidence: 0.98),
            OCRLine(.footer, "TST • EN", confidence: 0.99),
            OCRLine(.footer, "R 0047", confidence: 0.98)
        ])
        await model.accept(disputed, captureID: original, trigger: .automatic)
        try #require(model.review?.reason == .noExactMatch)
        await model.deferChoice()
        switch intervening {
        case "incomplete":
            await model.accept(CardEvidence(face: .front), captureID: UUID(), trigger: .automatic)
            try #require(model.review?.reason == .missingEvidence)
        case "differentCard":
            await model.accept(reading(catalog.glade), captureID: UUID(), trigger: .automatic)
            try #require(model.finishPrinting == catalog.glade)
        default:
            await model.manualSelection().choose(catalog.glade)
            try #require(model.finishPrinting == catalog.glade)
        }
        if intervening == "manualSave" {
            await model.chooseFinish(.foil)
        } else {
            await model.deferChoice()
        }
        let later = UUID()
        await model.accept(reading(catalog.river), captureID: later, trigger: .automatic)
        #expect(model.canScan)
        let separateCopy = intervening == "differentCard"
        let manualCount = intervening == "manualSave" ? 1 : 0
        #expect(model.count == manualCount + (separateCopy ? 1 : 0))
        #expect(model.unresolvedCount == 2 - manualCount)
        await model.end()
        model.reviewNext()
        try #require(model.review?.reason == .noExactMatch)
        await model.choosePrinting(catalog.river.id)
        #expect(model.unresolvedCount == 1 - manualCount)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        let riverIDs = copies.filter { $0.printingID == catalog.river.id }.map(\.id)
        let expected: Set<UUID> = separateCopy ? [original, later] : [original]
        #expect(Set(riverIDs) == expected)
        #expect(copies.count == expected.count + manualCount)
        #expect(copies.allSatisfy { $0.sync.deletedAt == nil })
    }

    @Test(arguments: [0, 1, 4])
    func shutterBeforeTheNextLiveReadingDoesNotLockOutThePreviousCard(staleFrames: Int) async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        func frame(_ name: String, _ number: String) -> CameraText {
            CameraText(
                title: [.init(text: name, confidence: 0.98)],
                footer: [.init(text: "TST • EN", confidence: 0.99), .init(text: number, confidence: 0.98)]
            )
        }
        let river = frame("River Gate", "R 0042")
        let glade = frame("Green Glade", "R 0091")
        var gate = CaptureGate()
        let first = UUID()
        for _ in 0..<2 { #expect(gate.observe(river, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(river, focusStable: true, exposureStable: true) == true)
        gate.finish(still: river)
        await model.accept(river.evidence, captureID: first, trigger: .automatic)
        for _ in 0..<staleFrames { #expect(gate.observe(river, focusStable: true, exposureStable: true) == false) }
        try #require(gate.manual() == true)
        gate.finish(still: glade)
        await model.accept(glade.evidence, captureID: UUID(), trigger: .shutter)
        try #require(model.finishPrinting == catalog.glade)
        await model.deferChoice()
        gate.suspend()
        for _ in 0..<4 { #expect(gate.observe(glade, focusStable: true, exposureStable: true) == false) }
        for _ in 0..<2 { #expect(gate.observe(river, focusStable: true, exposureStable: true) == false) }
        try #require(gate.observe(river, focusStable: true, exposureStable: true) == true)
        gate.finish(still: river)
        let next = UUID()
        await model.accept(river.evidence, captureID: next, trigger: .automatic)
        #expect(model.unresolvedCount == 1)
        #expect(model.recent.map(\.id) == [next, first])
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(Set(copies.map(\.id)) == [first, next])
    }

    @Test func aWeakMisreadFooterCannotDisplaceADeferredTitle() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let deferred = UUID()
        let first = CardTextParser.parse([
            OCRLine(.title, "River Gate", confidence: 0.98),
            OCRLine(.footer, "TST • EN", confidence: 0.99),
            OCRLine(.footer, "R 0047", confidence: 0.84)
        ])
        await model.accept(first, captureID: deferred, trigger: .automatic)
        try #require(model.review?.reason == .lowConfidence)
        await model.deferChoice()
        await model.accept(reading(catalog.river), captureID: UUID(), trigger: .automatic)
        #expect(model.count == 0)
        #expect(model.unresolvedCount == 1)
        #expect(model.canScan)
        let next = UUID()
        await model.accept(reading(catalog.glade), captureID: next, trigger: .automatic)
        try #require(model.finishPrinting == catalog.glade)
        await model.chooseFinish(.foil)
        await model.end()
        model.reviewNext()
        await model.choosePrinting(catalog.river.id)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.count == 2)
        #expect(copies.first { $0.id == deferred }?.printingID == catalog.river.id)
        #expect(copies.first { $0.id == next }?.printingID == catalog.glade.id)
    }

    @Test func anExactFooterDistinguishesAnotherPrintingOfADeferredTitle() async throws {
        let store = try AppDatabase()
        let model = scanner(store)
        await model.prepare()
        let deferred = UUID()
        await model.accept(reading(catalog.river, confidence: 0.8), captureID: deferred, trigger: .automatic)
        try #require(model.review?.reason == .lowConfidence)
        await model.deferChoice()
        await model.accept(reading(catalog.river), captureID: UUID(), trigger: .automatic)
        #expect(model.count == 0)
        let other = UUID()
        await model.accept(reading(catalog.older), captureID: other, trigger: .automatic)
        #expect(model.recent.map(\.id) == [other])
        #expect(model.recent.first?.printing == catalog.older)
        #expect(model.unresolvedCount == 1)
        await model.end()
        model.reviewNext()
        await model.choosePrinting(catalog.river.id)
        let saved = try await store.copies(of: nil, includeDeleted: true)
        #expect(saved.count == 2)
        #expect(Set(saved.map(\.id)) == [deferred, other])
        #expect(Set(saved.map(\.printingID)) == [catalog.river.id, catalog.older.id])
    }
}

extension ScanSessionTests {
    @Test func settingsOnlyChangeANewSessionOrAnUntouchedDefault() async throws {
        let store = try AppDatabase()
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let settings = SettingsModel(preferences: service.preferences)
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation,
            preferences: service.preferences
        )
        try await settings.setDefaultCondition(.played)
        await session.prepare()
        #expect(session.condition == .played)
        try await settings.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.condition == .damaged)
        session.configure(destination: .collection, condition: .nearMint)
        try await settings.setDefaultCondition(.played)
        await session.prepare()
        #expect(session.condition == .nearMint)
        await session.accept(reading(catalog.river), captureID: UUID())
        try await settings.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.condition == .nearMint)
        #expect(session.recent.first?.copy.condition == .nearMint)
        await session.undo()
        await session.prepare()
        #expect(session.condition == .nearMint)
        await session.end()
        session.scanAgain()
        #expect(session.condition == .damaged)
        await session.accept(reading(catalog.river), captureID: UUID())
        #expect(session.recent.first?.copy.condition == .damaged)
        let saved = try await store.copies(of: catalog.river.id, includeDeleted: false)
        #expect(saved.map(\.condition) == [.damaged])
    }

    @Test func repeatedDeckLabelsInScanIdentifyTheSamePhysicalLocationsAsCollection() async throws {
        let store = try AppDatabase()
        let a = try await store.createDeck(named: "Morning mist")
        let b = try await store.createDeck(named: "Morning mist")
        let c = try await store.createDeck(named: "Collection")
        let d = try await store.createDeck(named: "Morning mist (deck 1)")
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        let model = scanner(store)
        await model.prepare()
        var labels = Set(["Collection"])
        for deck in [a, b, c, d] {
            model.configure(destination: .deck(deck.id), condition: .nearMint)
            #expect(model.destinationName == collection.name(of: .deck(deck.id)))
            labels.insert(model.destinationName)
        }
        #expect(labels.count == 5)
        model.configure(destination: .deck(b.id), condition: .nearMint)
        await model.accept(reading(catalog.river), captureID: UUID())
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.map(\.location) == [.deck(b.id)])
    }

    @Test func firstCaptureRetainsItsConditionWhenSettingsChangeDuringRecognition() async throws {
        let store = try AppDatabase()
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let resolver = HeldRecognition(catalog)
        let session = ScanSessionModel(
            repository: store, recognizer: resolver, valuation: service.valuation,
            preferences: service.preferences
        )
        try await service.preferences.setDefaultCondition(.played)
        await session.prepare()
        #expect(session.condition == .played)
        let first = Task { await session.accept(reading(catalog.river), captureID: UUID()) }
        await resolver.waitForStart()
        try await service.preferences.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.condition == .played)
        await resolver.release()
        await first.value
        #expect(session.recent.first?.copy.condition == .played)
        await session.end()
        session.scanAgain()
        #expect(session.condition == .damaged)
    }

    @Test(arguments: [false, true])
    func theSummaryUsesPricesFromADeferredReviewWithoutFilingIt(priceRemoved: Bool) async throws {
        let store = try AppDatabase()
        let card = catalog.river
        let date = Date.now
        let old = date.addingTimeInterval(-2 * MarketState.quoteLifetime)
        let previous = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: priceRemoved ? 3_000 : 700,
            retrievedAt: old, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: old, prices: [previous])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { true }, now: { date })
        let resolver = HeldRecognition(catalog)
        let scan = ScanSessionModel(repository: store, recognizer: resolver, valuation: services.valuation)
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        let original = try #require(scan.recent.first)
        #expect(scan.highValue.count == (priceRemoved ? 1 : 0))
        let capture = Task { await scan.accept(reading(card, confidence: 0.84), captureID: UUID()) }
        await resolver.waitForStart()
        let updated = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: priceRemoved ? nil : 3_000,
            retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [updated])
        await resolver.release()
        await capture.value
        #expect(scan.review?.reason == .lowConfidence)
        await scan.deferChoice()
        await scan.end()
        #expect(scan.showingSummary && scan.count == 1 && scan.unresolvedCount == 1)
        #expect(scan.highValue.map(\.id) == (priceRemoved ? [] : [original.id]))
        #expect(scan.value(for: card, finish: .nonfoil)?.price == updated)
        let live = try await store.copies(of: nil, includeDeleted: false)
        #expect(live == [original.copy])
        let lookups = await cards.requests
        let conversions = await rates.requests
        #expect(lookups.isEmpty && conversions.isEmpty)
    }

    @Test func aDelayedReviewRefreshesTheVisibleValueListWithoutFilingAnotherCopy() async throws {
        let store = try AppDatabase()
        let card = catalog.river
        let date = Date.now
        let old = date.addingTimeInterval(-2 * MarketState.quoteLifetime)
        let previous = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 700, retrievedAt: old, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: old, prices: [previous])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let owned = try await store.add(card, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1)
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { false }, now: { date })
        let resolver = HeldRecognition(catalog)
        let scan = ScanSessionModel(repository: store, recognizer: resolver, valuation: services.valuation)
        await scan.prepare()
        let capture = Task { await scan.accept(reading(card, confidence: 0.84), captureID: UUID()) }
        await resolver.waitForStart()
        let value = ValueModel(
            repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store)
        )
        scan.inventoryObserver = value
        await value.reload()
        #expect(value.list?.unconfirmed.first?.total == 700)
        // The catalogue can commit a price before the resolver asks for review.
        let updated = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 3_000, retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [updated])
        await resolver.release()
        await capture.value
        #expect(scan.review?.reason == .lowConfidence)
        #expect(scan.count == 0 && !scan.canUndo)
        #expect(value.list?.nearMint.first?.total == 3_000)
        #expect(value.list?.unconfirmed.isEmpty == true)
        let live = try await store.copies(of: nil, includeDeleted: false)
        #expect(live == owned)
        let lookups = await cards.requests
        let conversions = await rates.requests
        #expect(lookups.isEmpty && conversions.isEmpty)
    }

    @Test func openingCollectionDuringRecognitionKeepsTheListAndOpenDetailInSyncThroughUndo() async throws {
        let store = try AppDatabase()
        let original = try await store.add(
            catalog.river, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1
        )
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let resolver = HeldRecognition(catalog)
        let scan = ScanSessionModel(repository: store, recognizer: resolver, valuation: service.valuation)
        await scan.prepare()
        let captureID = UUID()
        let capture = Task { await scan.accept(reading(catalog.river), captureID: captureID) }
        await resolver.waitForStart()

        let library = CollectionModel(repository: store, valuation: service.valuation)
        scan.inventoryObserver = library
        try await library.reload()
        library.filters.search = "River"
        let group = try #require(library.rows.first)
        let detail = CopyDetailModel(collection: library, group: group)
        await detail.load()
        #expect(detail.copies == original)
        #expect(library.copyCount == 1)
        await resolver.release()
        await capture.value
        #expect(scan.recent.map(\.id) == [captureID])
        #expect(library.copyCount == 2)
        #expect(library.visibleCount == 2)
        #expect(library.rows.map(\.quantity) == [2])
        #expect(Set(detail.copies.map(\.id)) == Set(original.map(\.id) + [captureID]))
        #expect(detail.actionTarget == original.first)
        // The inverse change must also reach a detail that selected the scanned copy.
        detail.select(captureID)
        #expect(detail.actionTarget?.id == captureID)
        await scan.undo()
        #expect(scan.count == 0)
        #expect(library.filters.search == "River")
        #expect(library.copyCount == 1)
        #expect(library.visibleCount == 1)
        #expect(detail.copies == original)
        #expect(detail.actionTarget == original.first)
        let live = try await store.copies(of: nil, includeDeleted: false)
        #expect(live == original)
    }

    @Test func scanUndoAfterACollectionMoveCannotRemoveOrDuplicateTheMovedCopy() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let session = scanner(store)
        await session.prepare()
        await session.accept(reading(catalog.river), captureID: UUID())
        let filed = try #require(session.recent.first)
        let library = CollectionModel(repository: store)
        try await library.reload()
        let moved = try await library.move(filed.copy, to: .deck(deck.id))
        await session.prepare()
        await session.undo()
        #expect(!session.canUndo)
        #expect(session.failedUndos.map(\.id) == [filed.id])
        #expect(session.message != nil)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies == [moved])
        #expect(moved.id == filed.id)
        #expect(moved.location == .deck(deck.id))
        #expect(library.copyCount == 1)
        #expect(library.count(at: .collection) == 0)
        #expect(library.count(at: .deck(deck.id)) == 1)
    }
}

private actor ScanDefaults: SettingsRepository {
    private var threshold = ValueThreshold.defaultCents
    func valueThreshold() -> Int64 { threshold }
    func setValueThreshold(_ cents: Int64) { threshold = cents }

    private var condition = CardCondition.nearMint
    private var seenRead = false
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()

    func setDefaultCondition(_ value: CardCondition) { condition = value }

    func defaultCondition() async -> CardCondition {
        guard !seenRead else { return condition }
        seenRead = true
        let original = condition
        started.continuation.finish()
        for await _ in release.stream {}
        return original
    }

    func waitForRead() async { for await _ in started.stream {} }
    func complete() { release.continuation.finish() }
    func finishedPreparation() { started.continuation.finish() }
}

extension ScanSessionTests {
    @Test func returningToScanBeforeTheLastPreparationFinishesUsesTheLatestSettings() async throws {
        let store = try AppDatabase()
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let defaults = ScanDefaults()
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation,
            preferences: defaults
        )
        await defaults.setDefaultCondition(.played)
        let first = Task {
            await session.prepare()
            await defaults.finishedPreparation()
        }
        await defaults.waitForRead()
        guard !session.canScan else {
            await defaults.complete()
            await first.value
            Issue.record("Opened the camera before reading the saved default")
            return
        }
        await defaults.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.canScan)
        #expect(session.condition == .damaged)
        await defaults.complete()
        await first.value
        #expect(session.condition == .damaged)
        await session.accept(reading(catalog.river), captureID: UUID())
        #expect(session.recent.first?.copy.condition == .damaged)
    }

    @Test func unreadableDefaultMustNotSilentlyFileANearMintCopy() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation,
            preferences: service.preferences
        )
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('defaultCondition', 'unknown')")
        }
        await session.prepare()
        #expect(!session.canScan)
        #expect(session.message != nil)
        await session.accept(reading(catalog.river), captureID: UUID())
        let stored = try await store.copies(of: nil, includeDeleted: true)
        #expect(stored.isEmpty)
        try await store.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.canScan)
        #expect(session.message == nil)
        #expect(session.condition == .damaged)
    }
}

extension ScanSessionTests {
    @Test func changingPreferencesDuringFinishSelectionCannotReclassifyThePendingCard() async throws {
        let store = try AppDatabase()
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation,
            preferences: service.preferences
        )
        try await store.setDefaultCondition(.played)
        await session.prepare()
        await session.accept(reading(catalog.glade), captureID: UUID())
        try #require(session.finishPrinting == catalog.glade)
        try await store.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.condition == .played)
        await session.chooseFinish(.foil)
        #expect(session.recent.first?.copy.condition == .played)
        await session.end()
        session.scanAgain()
        #expect(session.condition == .damaged)
    }

    @Test func anUnreadableNewDefaultDoesNotStrandTheCurrentSessionOrCarryAnOldDefaultForward() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: service.valuation,
            preferences: service.preferences
        )
        try await store.setDefaultCondition(.played)
        await session.prepare()
        await session.accept(reading(catalog.river), captureID: UUID())
        try await queue.write { db in
            try db.execute(sql: "UPDATE settings SET value = 'invalid' WHERE key = 'defaultCondition'")
        }
        await session.prepare()
        #expect(session.canUndo)
        #expect(session.condition == .played)
        await session.end()
        #expect(session.showingSummary)
        session.scanAgain()
        #expect(!session.canScan)
        #expect(session.message != nil)
        try await store.setDefaultCondition(.damaged)
        await session.prepare()
        #expect(session.condition == .damaged)
        #expect(session.message == nil)
        #expect(session.canScan)
        let existing = try await store.copies(of: nil, includeDeleted: false)
        #expect(existing.map(\.condition) == [.played])
    }
}

extension ScanSessionTests {
    @Test(arguments: [false, true], [false, true])
    func reopeningAReviewFromTheSummaryRechecksOtherEditions(keepUnresolved: Bool, removePrice: Bool) async throws {
        let store = try AppDatabase()
        let card = catalog.river
        let date = Date.now
        let initial = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: removePrice ? 3_000 : 700,
            retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [initial])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let scan = scanner(store)
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        let first = try #require(scan.recent.first)
        await scan.accept(reading(card, footer: false), captureID: UUID())
        await scan.deferChoice()
        await scan.end()
        #expect(scan.showingSummary && scan.unresolvedCount == 1)
        #expect(scan.highValue.count == (removePrice ? 1 : 0))
        scan.reviewNext()
        // An edition search can write a new quote for the first copy even
        // if the user doesn't choose that printing for the second card.
        let revised = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: removePrice ? nil : 3_000,
            retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [revised])
        await scan.viewAllPrintings(of: card.id)
        #expect(scan.review?.candidates.count == 3)
        if keepUnresolved {
            await scan.deferChoice()
        } else {
            await scan.choosePrinting(catalog.older.id)
            await scan.prices.pending[catalog.older.id]?.value
        }
        #expect(scan.showingSummary && !scan.needsChoice)
        #expect(scan.unresolvedCount == (keepUnresolved ? 1 : 0))
        #expect(scan.highValue.map(\.id) == (removePrice ? [] : [first.id]))
        #expect(scan.value(for: card, finish: .nonfoil)?.price == revised)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == (keepUnresolved ? 1 : 2))
        #expect(copies.filter { $0.printingID == card.id } == [first.copy])
    }

    @Test(arguments: [false, true])
    func suppressingAnAutomaticRepeatStillUpdatesTheOwnedPrice(multipleFinishes: Bool) async throws {
        let store = try AppDatabase()
        let card = multipleFinishes ? catalog.glade : catalog.river
        let date = Date.now
        let old = date.addingTimeInterval(-2 * MarketState.quoteLifetime)
        let previous = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 700, retrievedAt: old, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: old, prices: [previous])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { true }, now: { date })
        let resolver = HeldRecognition(catalog)
        let scan = ScanSessionModel(repository: store, recognizer: resolver, valuation: services.valuation)
        await scan.prepare()
        await scan.selectManually(card)
        if multipleFinishes { await scan.chooseFinish(.nonfoil) }
        await scan.prices.pending[card.id]?.value
        let first = try #require(scan.recent.first)
        let capture = Task { await scan.accept(reading(card), captureID: UUID(), trigger: .automatic) }
        await resolver.waitForStart()
        let value = ValueModel(
            repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store)
        )
        scan.inventoryObserver = value
        await value.reload()
        #expect(value.list?.unconfirmed.first?.total == 700)
        let updated = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 3_000, retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [updated])
        await resolver.release()
        await capture.value
        #expect(!scan.needsChoice && scan.count == 1 && scan.canUndo)
        #expect(value.list?.nearMint.first?.total == 3_000)
        #expect(value.list?.unconfirmed.isEmpty == true)
        #expect(scan.highValue.map(\.id) == [first.id])
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies == [first.copy])
        let priceRequests = await cards.requests
        let rateRequests = await rates.requests
        #expect(priceRequests.isEmpty && rateRequests.isEmpty)
    }

    @Test func aFailedSaveStillPublishesTheCataloguePriceWithoutAddingACopy() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let card = catalog.river
        let date = Date.now
        let scan = scanner(store)
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        let first = try #require(scan.recent.first)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let values = ValueModel(
            repository: store, valuation: service.valuation, settings: SettingsModel(preferences: store)
        )
        scan.inventoryObserver = values
        await values.reload()
        #expect(scan.highValue.isEmpty && values.list?.nearMint.isEmpty == true)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER stopSave BEFORE INSERT ON recognitionEvents
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        let price = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 3_000, retrievedAt: date, source: "Fixture"
        )
        try await store.cachePrintings([card], alias: nil, at: date, prices: [price])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        await scan.accept(reading(card), captureID: UUID())
        #expect(scan.unsaved?.printing.id == card.id)
        #expect(scan.count == 1 && scan.highValue.map(\.id) == [first.id])
        #expect(values.list?.nearMint.first?.total == 3_000)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies == [first.copy])
    }

    @Test func alertsFollowCorrectionsAndDeletionsWithoutGrantingUndoOfAnEditedCopy() async throws {
        let store = try AppDatabase()
        let date = Date.now
        let card = catalog.glade
        try await store.cachePrintings([card], alias: nil, at: date, prices: [
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 500, retrievedAt: date, source: "Fixture"),
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 3_000, retrievedAt: date, source: "Fixture")
        ])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let scan = scanner(store)
        let collection = CollectionModel(repository: store)
        collection.scanSession = scan
        await scan.prepare()
        for finish in [CardFinish.foil, .foil, .nonfoil] {
            await scan.selectManually(card)
            await scan.chooseFinish(finish)
        }
        await scan.prices.pending[card.id]?.value
        let filed = Array(scan.recent.reversed())
        try #require(filed.count == 3)
        #expect(scan.highValue.map(\.id) == [filed[0].id, filed[1].id])
        let lower = try await collection.edit(filed[0].copy, finish: .nonfoil, condition: .nearMint)
        #expect(scan.highValue.map(\.id) == [filed[1].id])
        try await collection.delete(filed[1].copy)
        #expect(scan.highValue.isEmpty)
        let higher = try await collection.edit(filed[2].copy, finish: .foil, condition: .played)
        // An earlier callback with the original finish can arrive after a correction.
        scan.copyChanged(filed[2].copy)
        await scan.prepare()
        #expect(scan.highValue.map(\.copy) == [higher])
        await scan.undo()
        #expect(scan.failedUndos.map(\.id) == [higher.id])
        await scan.end()
        #expect(scan.showingSummary && scan.count == 3)
        #expect(scan.highValue.map(\.copy) == [higher])
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(Set(copies) == [lower, higher])
        scan.scanAgain()
        #expect(scan.count == 0 && scan.highValue.isEmpty)
    }
}
