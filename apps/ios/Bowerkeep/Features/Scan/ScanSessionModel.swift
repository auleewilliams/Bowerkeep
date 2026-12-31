import Foundation
import Observation

struct FiledScan: Identifiable {
    let printing: CardPrinting
    let copy: OwnedCardCopy
    private(set) var includesEdition = false
    var id: UUID { copy.id }

    var spokenPrinting: String {
        let label = "\(printing.name), \(printing.printingLabel), \(copy.finish.label)"
        return includesEdition ? "\(label), \(printing.confirmedEdition)" : label
    }

    static func recent(in session: [FiledScan]) -> [FiledScan] {
        session.suffix(3).reversed().map { item in
            var row = item
            row.includesEdition = session.contains { other in
                other.printing.id != item.printing.id &&
                    other.copy.finish == item.copy.finish &&
                    other.printing.name == item.printing.name &&
                    other.printing.printingLabel == item.printing.printingLabel
            }
            return row
        }
    }

    func confirmation(compact: Bool) -> String {
        let prefix = compact ? "+1" : "Added"
        return "\(prefix) \(printing.name) · \(copy.finish.label)"
    }
}

/// A pending choice exists only for the current session. The store receives IDs and
/// decision metadata, never the original evidence or any part of the viewfinder.
private struct Reading {
    let id: UUID
    let evidence: CardEvidence
    var trigger: ScanTrigger = .shutter
    let started = ContinuousClock.now
    var candidates: [UUID] = []
    var reviewed = false
    // Only the first camera lookup can establish that the observed title
    // and footer belong together. Expanding a review must not change it.
    var footerMatchesTitle = false

    func record(resolvingDeferred: Bool) -> ScanRecord {
        let fields = [
            evidence.title.confidence, evidence.setCode.confidence, evidence.collectorNumber.confidence,
            evidence.language.confidence, evidence.copyrightYear.confidence
        ]
        let minimum = fields.compactMap { $0 }.filter { (0...1).contains($0) }.min()
        let duration = started.duration(to: .now).components
        let milliseconds = Int(duration.seconds) * 1_000 + Int(duration.attoseconds / 1_000_000_000_000_000)
        return ScanRecord(
            id: id, recordedAt: .now, confidence: minimum, candidates: candidates,
            latencyMilliseconds: minimum == nil ? nil : max(0, milliseconds),
            reviewed: reviewed, resolvingDeferred: resolvingDeferred
        )
    }
}

/// Only match against a new, independently resolved printing. Never turn a
/// partial reading or a fuzzy candidate into a choice on the user's behalf.
private struct HeldCard {
    let printingID: UUID?
    let footer: CardEvidence.Footer?
    let fallbackTitle: String?
    let face: OCRLine.Face

    init(_ reading: Reading, printingID: UUID?) {
        self.printingID = printingID
        let evidence = reading.evidence
        // A weak or disputed pair can suppress a repeat but cannot establish
        // that the next reading of the same title is a different edition.
        footer = evidence.observedFooter
        let distinguishesEditions = reading.footerMatchesTitle && evidence.reliableFooter != nil
        fallbackTitle = distinguishesEditions ? nil : evidence.title.value
        face = evidence.face
    }

    func matches(_ printing: CardPrinting) -> Bool {
        if printing.id == printingID { return true }
        if let footer, printing.setCode.lowercased() == footer.code,
           printing.collectorNumber.lowercased() == footer.number { return true }
        guard let fallbackTitle else { return false }
        return printing.agrees(with: fallbackTitle, on: face)
    }
}

/// Only the visible inventory needs notifications for late results.
@MainActor
protocol ScanInventoryObserver: AnyObject {
    func refreshAfterWrite(to printingID: UUID) async
    func reloadValues() async
}

@MainActor @Observable
final class ScanSessionModel {
    private struct Choice {
        let promptID = UUID()
        let reading: Reading
        let decision: PrintingDecision

        var heldCard: HeldCard {
            switch decision {
            case let .ready(printing, _), let .chooseFinish(printing, _):
                HeldCard(reading, printingID: printing.id)
            case .review:
                HeldCard(reading, printingID: nil)
            }
        }
    }

    /// A button can be tapped twice before SwiftUI replaces the sheet. Bind the action
    /// to the particular prompt on screen, even when the next card has identical options.
    @MainActor
    struct DecisionActions {
        fileprivate let session: ScanSessionModel
        let promptID: UUID?

        var isCurrent: Bool { session.prepared && promptID != nil && session.choice?.promptID == promptID }
        private var current: ScanSessionModel? { isCurrent ? session : nil }

        func viewAllPrintings(of id: UUID) async { await current?.viewAllPrintings(of: id) }
        func choosePrinting(_ id: UUID) async { await current?.choosePrinting(id) }
        func chooseFinish(_ finish: CardFinish) async { await current?.chooseFinish(finish) }
        func retrySave() async { await current?.retrySave() }
        func deferChoice() async { await current?.deferChoice() }
        func discardChoice() async { await current?.discardChoice() }
    }

    var decisionActions: DecisionActions {
        DecisionActions(session: self, promptID: choice?.promptID)
    }

    /// A search can start from an empty viewfinder or a particular review. Consume
    /// its selection before suspending so a late tap can never file the next card.
    @MainActor
    final class ManualSelection {
        private weak var session: ScanSessionModel?
        private let sessionID: UUID
        private let promptID: UUID?

        fileprivate init(_ session: ScanSessionModel) {
            self.session = session
            sessionID = session.sessionID
            promptID = session.choice?.promptID
        }

        func cancel() {
            if let session, session.manualSearch === self { session.manualSearch = nil }
            session = nil
        }

        func choose(_ printing: CardPrinting) async {
            guard let session else { return }
            cancel()
            guard session.sessionID == sessionID, session.choice?.promptID == promptID else { return }
            await session.selectManually(printing)
        }
    }

    private(set) var manualSearch: ManualSelection?

    @discardableResult
    func manualSelection() -> ManualSelection {
        manualSearch?.cancel()
        let search = ManualSelection(self)
        manualSearch = search
        return search
    }

    private let repository: any ScanRepository
    private let preferences: (any SettingsRepository)?
    private let recognizer: any PrintingRecognizing
    private let confirm: @MainActor () -> Void
    let edits = LibraryEdits()
    let prices: ScanPrices
    @ObservationIgnored weak var inventoryObserver: (any ScanInventoryObserver)?
    @ObservationIgnored private var preparationID = UUID()
    private var savedCondition: CardCondition?
    private var configured = false
    private var sessionID = UUID()
    private(set) var startedAt = Date.now
    private(set) var endedAt: Date?
    private(set) var destination = InventoryLocation.collection
    private(set) var condition = CardCondition.nearMint
    private(set) var decks: [Deck] = []
    private(set) var deckNames: [UUID: String] = [:]
    private(set) var message: String?
    private(set) var failedUndos: [FiledScan] = []
    private(set) var busy = false
    private(set) var prepared = false
    private var ending = false
    private var recorded = false
    private var undoAvailable = false
    private var lookingUp = false
    private var undoTask: Task<Void, Never>?
    // Determine which recent labels need an edition only when the tally
    // changes. A new preview frame must not search the entire session.
    private var filed: [FiledScan] = [] {
        didSet { recent = FiledScan.recent(in: filed) }
    }
    private var changedCopies: [UUID: OwnedCardCopy] = [:]
    private var deferred: [Choice] = []
    private var choice: Choice?
    private var queue: [Reading] = []
    @ObservationIgnored private var seen = Set<UUID>()
    // A manual decision or a partial reading can occur while the original
    // card is still in the guide. Keep each of those possible readings.
    @ObservationIgnored private var heldCards: [HeldCard] = []
    var threshold = ValueThreshold.defaultCents

    init(
        repository: any ScanRepository, recognizer: any PrintingRecognizing,
        valuation: any ValuationService, preferences: (any SettingsRepository)? = nil,
        confirm: @escaping @MainActor () -> Void = {}
    ) {
        self.repository = repository
        self.preferences = preferences
        self.recognizer = recognizer
        self.prices = ScanPrices(valuation: valuation)
        self.confirm = confirm
    }

    var showingSummary: Bool { endedAt != nil }
    var needsChoice: Bool { choice != nil }
    var canScan: Bool { prepared && !ending && !showingSummary && !needsChoice }
    var canConfigure: Bool { canScan && !busy && !recorded }
    var canUndo: Bool { canScan && (!busy || lookingUp) && undoTask == nil && undoAvailable }
    var count: Int { filed.count }
    private(set) var recent: [FiledScan] = []
    var unresolvedCount: Int { deferred.count }
    var pendingCount: Int { queue.count }
    var review: PrintingReview? { choice?.decision.reviewDetails }
    var evidence: CardEvidence? { choice?.reading.evidence }
    var finishPrinting: CardPrinting? {
        guard case let .chooseFinish(printing, _) = choice?.decision else { return nil }
        return printing
    }
    var unsaved: (printing: CardPrinting, finish: CardFinish)? {
        guard case let .ready(printing, finish) = choice?.decision else { return nil }
        return (printing, finish)
    }
    var finishes: [CardFinish] {
        guard case let .chooseFinish(_, choices) = choice?.decision else { return [] }
        return choices
    }

    var highValue: [FiledScan] {
        filed.compactMap { item in
            let copy = changedCopies[item.id] ?? item.copy
            guard copy.sync.deletedAt == nil,
                  let cents = value(for: item.printing, finish: copy.finish)?.audMinorUnits,
                  cents >= threshold else { return nil }
            return FiledScan(printing: item.printing, copy: copy)
        }
    }

    /// Keep the original filing revision for Undo. A later correction changes
    /// the alert, but must never allow Undo to delete the edited copy.
    func copyChanged(_ copy: OwnedCardCopy) {
        guard let original = filed.first(where: { $0.id == copy.id }),
              original.printing.id == copy.printingID,
              copy.sync.revision > (changedCopies[copy.id] ?? original.copy).sync.revision else { return }
        changedCopies[copy.id] = copy
    }

    func value(for printing: CardPrinting, finish: CardFinish) -> IndicativeValue? {
        prices.value(for: printing.id, finish: finish)
    }

    private var context: ScanContext {
        ScanContext(id: sessionID, destination: destination, condition: condition, startedAt: startedAt)
    }

    static let readError = "Couldn’t load your destinations or default condition. Check Settings in Collection and try again."

    /// Each visit reads Settings again. A delayed response from an earlier
    /// visit must not overwrite a newer choice or interrupt a capture.
    func prepare() async {
        guard !ending else { return }
        let request = UUID()
        preparationID = request
        if canConfigure && !configured && manualSearch == nil { prepared = false }
        await prices.reloadCached()
        guard request == preparationID, !Task.isCancelled else { return }
        let destinations: [Deck]
        do {
            destinations = try await repository.decks(includeDeleted: false)
        } catch {
            guard request == preparationID, !Task.isCancelled else { return }
            // A rename may have given this label to a different deck. Pause
            // new captures without losing the chosen ID, pending work or Undo.
            decks = []
            deckNames = [:]
            savedCondition = nil
            prepared = false
            if message == nil { message = Self.readError }
            return
        }
        guard request == preparationID, !Task.isCancelled else { return }
        decks = destinations
        deckNames = Deck.labels(for: destinations)
        do {
            let preferred = try await preferences?.defaultCondition() ?? .nearMint
            guard request == preparationID, !Task.isCancelled else { return }
            savedCondition = preferred
            prepared = true
            if canConfigure && !configured && manualSearch == nil { condition = preferred }
        } catch {
            guard request == preparationID, !Task.isCancelled else { return }
            // Only the next session requires a new default. The current
            // condition remains valid once the destination has been verified.
            savedCondition = nil
            prepared = prepared || configured || recorded || needsChoice || busy
            guard prepared else {
                if message == nil { message = Self.readError }
                return
            }
        }
        if message == Self.readError { message = nil }
        await drain()
    }

    var canReplaceCollection: Bool {
        edits.canReplace && !busy && !ending && undoTask == nil && choice == nil && manualSearch == nil
            && deferred.isEmpty && queue.isEmpty
    }

    /// Close the capture and undo gates before suspending. Only failure may
    /// reactivate this generation of the scanner against its original inventory.
    func replacingCollection(_ replace: @MainActor () async -> Bool) async -> Bool {
        guard canReplaceCollection else { return false }
        let wasPrepared = prepared
        preparationID = UUID()
        ending = true
        prepared = false
        guard await edits.replacing(replace) else {
            ending = false
            prepared = wasPrepared
            return false
        }
        inventoryObserver = nil
        prices.reset()
        return true
    }

    func configure(destination: InventoryLocation, condition: CardCondition) {
        guard canConfigure else { return }
        if let id = destination.deckID, !decks.contains(where: { $0.id == id }) { return }
        self.destination = destination
        self.condition = condition
        configured = true
    }

    /// Freeze the destination while the repository closes its session and
    /// returns the cards in one transaction. A failure leaves Undo available.
    func removingDeck(_ id: UUID, perform remove: @MainActor (UUID?) async throws -> Void) async throws {
        // A retired scanner can still have the same deck IDs as the import.
        guard !ending else { throw DeckError.pendingScan }
        let current = destination == .deck(id)
        if current {
            guard !busy, manualSearch == nil, choice == nil, deferred.isEmpty, queue.isEmpty else {
                throw DeckError.pendingScan
            }
            busy = true
            ending = true
        }
        do {
            try await remove(current && recorded && !showingSummary ? sessionID : nil)
        } catch {
            if current {
                busy = false
                ending = false
            }
            throw error
        }
        preparationID = UUID()
        decks.removeAll { $0.id == id }
        deckNames = Deck.labels(for: decks)
        if current {
            busy = false
            ending = false
            endedAt = max(startedAt, .now)
            scanAgain()
        }
    }

    /// Still callbacks can overlap a slow catalogue lookup. Process the queued evidence
    /// in capture order, stopping at each decision until the user has dealt with it.
    func accept(_ evidence: CardEvidence, captureID: UUID, trigger: ScanTrigger = .shutter) async {
        guard prepared, !ending, !showingSummary, !Task.isCancelled, seen.insert(captureID).inserted else { return }
        queue.append(Reading(id: captureID, evidence: evidence, trigger: trigger))
        await drain()
    }

    private func drain() async {
        guard !busy, canScan, !queue.isEmpty else { return }
        busy = true
        defer { busy = false }
        while canScan, !queue.isEmpty {
            var reading = queue.removeFirst()
            message = nil
            lookingUp = true
            let decision: PrintingDecision
            do {
                let resolved = try await recognizer.recognize(reading.evidence)
                try Task.checkCancellation()
                decision = resolved
            } catch {
                // No guess is safe when the request was interrupted.
                decision = .review(PrintingReview(reason: .catalogue, candidates: [], warning: .unavailable))
            }
            lookingUp = false
            // Undo can overlap recognition. Only one write may update the tally at a time.
            await undoTask?.value
            switch decision {
            case let .ready(printing, _), let .chooseFinish(printing, _):
                // The shutter can file a second copy deliberately, even after Undo.
                if reading.trigger == .automatic, heldCards.contains(where: { $0.matches(printing) }) {
                    await refreshWithoutFiling(printing.id)
                    continue
                }
                // A different exact reading or an explicit shutter capture starts
                // a new copy, even if its finish is deferred. Searches bypass this.
                heldCards.removeAll(keepingCapacity: true)
                reading.footerMatchesTitle = true
            case let .review(review):
                // A conflicting number may be perfectly legible. Keep the title as
                // a second safeguard unless one candidate agrees with all three fields.
                reading.footerMatchesTitle = review.reason != .conflictingEvidence &&
                    !review.isStale && review.warning == nil && review.candidates.contains { candidate in
                        candidate.matches.contains(.title) && candidate.matches.contains(.setCode) &&
                            candidate.matches.contains(.collectorNumber)
                    }
            }
            // An earlier undo error belongs to that copy, never to this card's
            // save, retry or discard controls. Keep it in the session summary.
            message = nil
            await apply(decision, to: reading)
        }
    }

    private func apply(_ decision: PrintingDecision, to input: Reading) async {
        var reading = input
        switch decision {
        case let .review(review):
            reading.reviewed = true
            if reading.candidates.isEmpty { reading.candidates = review.candidates.map(\.id) }
            choice = Choice(reading: reading, decision: decision)
            // The catalogue can update an owned printing's price even when
            // this capture still needs an explicit choice.
            await inventoryObserver?.reloadValues()
        case let .chooseFinish(printing, _):
            reading.reviewed = true
            if reading.candidates.isEmpty { reading.candidates = [printing.id] }
            choice = Choice(reading: reading, decision: decision)
            await loadPrices(for: printing.id)
        case let .ready(printing, finish):
            if reading.candidates.isEmpty { reading.candidates = [printing.id] }
            await file(printing, finish: finish, reading: reading)
        }
    }

    private func refreshWithoutFiling(_ id: UUID) async {
        await prices.reloadRetained(id)
        await inventoryObserver?.reloadValues()
    }

    private func loadPrices(for id: UUID) async {
        await prices.load(id) { [weak self] in
            // The visible tab may have changed while the network was busy.
            await self?.inventoryObserver?.reloadValues()
        }
    }

    func viewAllPrintings(of id: UUID) async {
        guard prepared, !busy, let choice,
              let seed = review?.candidates.first(where: { $0.id == id }) else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let decision = try await recognizer.viewAllPrintings(of: seed.printing, for: choice.reading.evidence)
            guard let expanded = decision.reviewDetails, !expanded.candidates.isEmpty else {
                message = "Couldn’t find more printings. Check the set or search manually."
                return
            }
            await apply(decision, to: choice.reading)
        } catch {
            message = "Couldn’t load other printings. You can still choose from these results."
        }
    }

    func choosePrinting(_ id: UUID) async {
        guard prepared, !busy, let choice,
              let candidate = review?.candidates.first(where: { $0.id == id }) else { return }
        await select(candidate.printing, reading: choice.reading)
    }

    func selectManually(_ printing: CardPrinting) async {
        guard prepared, !busy, canScan || review != nil else { return }
        var reading = choice?.reading ?? Reading(id: UUID(), evidence: CardEvidence(face: .front))
        reading.reviewed = true
        await select(printing, reading: reading)
    }

    private func select(_ printing: CardPrinting, reading: Reading) async {
        guard printing.isSelectable else {
            message = "Choose an English paper printing with an available finish."
            return
        }
        busy = true
        message = nil
        await apply(.confirmed(printing), to: reading)
        busy = false
        await drain()
    }

    func chooseFinish(_ finish: CardFinish) async {
        guard prepared, !busy, let choice, let printing = finishPrinting, finishes.contains(finish) else { return }
        busy = true
        message = nil
        await file(printing, finish: finish, reading: choice.reading)
        busy = false
        await drain()
    }

    private func file(_ printing: CardPrinting, finish: CardFinish, reading: Reading) async {
        do {
            let copy = try await repository.fileScan(
                printing, finish: finish, record: reading.record(resolvingDeferred: showingSummary), in: context
            )
            recorded = true
            if !showingSummary {
                heldCards.append(HeldCard(reading, printingID: printing.id))
            }
            choice = nil
            deferred.removeAll { $0.reading.id == reading.id }
            filed.append(FiledScan(printing: printing, copy: copy))
            undoAvailable = !showingSummary
            confirm()
            await inventoryObserver?.refreshAfterWrite(to: printing.id)
            await loadPrices(for: printing.id)
            // Looking through other editions can also change an earlier card's price.
            if showingSummary { await prices.reloadCached() }
            return
        } catch InventoryError.invalidLocation {
            message = "That deck is unavailable. No copy was added. Check the destination before continuing."
        } catch {
            message = "Couldn’t save this copy. Check your storage and try again."
        }
        // Preserve the exact confirmation even if the user chose this card
        // by searching from a review with no original candidates.
        var retry = reading
        retry.reviewed = true
        choice = Choice(reading: retry, decision: .ready(printing, finish))
        await refreshWithoutFiling(printing.id)
    }

    func retrySave() async {
        guard prepared, !busy, let choice, let unsaved else { return }
        busy = true
        message = nil
        await file(unsaved.printing, finish: unsaved.finish, reading: choice.reading)
        busy = false
        await drain()
    }

    func deferChoice() async {
        guard prepared, !busy, let choice else { return }
        busy = true
        message = nil
        do {
            if showingSummary {
                await prices.reloadCached()
                deferred.removeAll { $0.reading.id == choice.reading.id }
            } else {
                try await repository.deferScan(choice.reading.record(resolvingDeferred: false), in: context)
                recorded = true
                heldCards.append(choice.heldCard)
            }
            deferred.append(choice)
            self.choice = nil
        } catch {
            message = "Couldn’t keep this card for review. Check your storage and try again."
        }
        busy = false
        await drain()
    }

    /// Failure to record a deferred reading must still allow a safe exit.
    func discardChoice() async {
        guard prepared, !busy, !showingSummary, let choice, message != nil else { return }
        heldCards.append(choice.heldCard)
        self.choice = nil
        message = nil
        await drain()
    }

    func undo(expected id: UUID? = nil) async {
        guard canUndo, let latest = filed.last, id == nil || id == latest.id else { return }
        let ownsQueue = !busy
        busy = true
        message = nil
        let transaction = Task { await reverse(latest) }
        undoTask = transaction
        await transaction.value
        undoTask = nil
        if ownsQueue {
            busy = false
            await drain()
        }
    }

    private func reverse(_ latest: FiledScan) async {
        failedUndos.removeAll { $0.id == latest.id }
        do {
            try await repository.undoScan(latest.copy, in: sessionID)
            filed.removeLast()
            undoAvailable = false
            await inventoryObserver?.refreshAfterWrite(to: latest.printing.id)
        } catch InventoryError.missingCopy {
            failedUndos.append(latest)
            undoAvailable = false
            message = "\(latest.printing.name) changed after scanning. Check the copy in Collection."
        } catch {
            failedUndos.append(latest)
            message = "Couldn’t undo \(latest.printing.name). Check the copy in Collection."
        }
    }

    func end() async {
        guard canScan, !busy else { return }
        busy = true
        message = nil
        ending = true
        defer { ending = false }
        let end = max(startedAt, Date.now)
        do {
            if recorded { try await repository.endScan(sessionID, at: end) }
            // A later review can update prices of earlier, already filed cards.
            await prices.reloadCached()
            endedAt = end
            undoAvailable = false
        } catch {
            message = "Couldn’t close this session. Your filed copies are still saved."
        }
        busy = false
    }

    func reviewNext() {
        guard showingSummary, !busy, choice == nil else { return }
        message = nil
        if let pending = deferred.first {
            choice = Choice(reading: pending.reading, decision: pending.decision)
        }
    }

    func scanAgain() {
        guard showingSummary, choice == nil, !busy else { return }
        manualSearch?.cancel()
        heldCards.removeAll()
        sessionID = UUID()
        startedAt = .now
        endedAt = nil
        configured = false
        prepared = savedCondition != nil
        if let savedCondition { condition = savedCondition }
        message = prepared ? nil : Self.readError
        recorded = false
        undoAvailable = false
        filed.removeAll()
        changedCopies.removeAll()
        failedUndos.removeAll()
        deferred.removeAll()
        queue.removeAll()
        seen.removeAll()
        prices.reset()
        if let id = destination.deckID, !decks.contains(where: { $0.id == id }) { destination = .collection }
    }
}
