import Foundation
import Observation

@MainActor @Observable
final class ManualSearchModel {
    enum Message {
        case noResults, invalidQuery, unavailable, incomplete
    }

    private enum Request {
        case name(String)
        case printing(set: String, number: String)
    }

    private let catalog: any PrintingCatalog
    private var expansionSeeds = Set<UUID>()
    @ObservationIgnored private var revision = UUID()
    var query = "" { didSet { if oldValue != query { clearResults() } } }
    var setCode = "" { didSet { if oldValue != setCode { clearResults() } } }
    var collectorNumber = "" { didSet { if oldValue != collectorNumber { clearResults() } } }
    private(set) var matches: [CardPrinting] = []
    private(set) var stale = false
    private(set) var message: Message?
    private(set) var searching = false

    init(catalog: any PrintingCatalog) {
        self.catalog = catalog
    }

    private var request: Request? {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = setCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = collectorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, code.isEmpty, number.isEmpty { return .name(title) }
        guard title.isEmpty, !code.isEmpty, !number.isEmpty else { return nil }
        // Printed padding differs from catalogue numbers. Keep the original input
        // in the field and preserve suffixes and non-numeric identifiers exactly.
        if let parts = number.wholeMatch(of: #/([0-9]{1,5})([a-zA-Z★†]?)/#), let digits = Int(parts.1) {
            return .printing(set: code.uppercased(), number: String(digits) + String(parts.2))
        }
        return .printing(set: code.uppercased(), number: number)
    }

    var canSearch: Bool { request != nil && !searching }

    func reset() {
        query = ""
        setCode = ""
        collectorNumber = ""
        clearResults()
    }

    private func clearResults() {
        revision = UUID()
        searching = false
        matches = []
        expansionSeeds.removeAll()
        message = nil
        stale = false
    }

    func canExpand(_ seed: CardPrinting) -> Bool { expansionSeeds.contains(seed.id) }

    /// A name lookup can return only the newest edition on a cold cache. Expand
    /// the chosen card explicitly and keep the original choices on interruption.
    func viewAllPrintings(of seed: CardPrinting) async {
        guard !searching, canExpand(seed), matches.contains(seed), !Task.isCancelled else { return }
        let token = revision
        searching = true
        message = nil
        defer {
            if token == revision { searching = false }
        }
        do {
            let result = try await catalog.allPrintings(of: seed)
            guard token == revision, !Task.isCancelled else { return }
            guard result.printings.contains(where: { $0.hasSameIdentity(as: seed) }) else {
                message = .incomplete
                return
            }
            matches = result.printings
            stale = result.isStale
            expansionSeeds = result.warning == nil ? [] : [seed.id]
            if result.warning != nil { message = .incomplete }
        } catch is CancellationError {
            return
        } catch {
            guard token == revision, !Task.isCancelled else { return }
            message = .incomplete
        }
    }

    func search() async {
        guard !searching, let request, !Task.isCancelled else { return }
        clearResults()
        let token = revision
        searching = true
        defer {
            if token == revision { searching = false }
        }
        do {
            let result: CatalogResult
            switch request {
            case let .name(title):
                result = try await catalog.fuzzy(name: title)
            case let .printing(code, number):
                result = try await catalog.exact(setCode: code, collectorNumber: number)
            }
            // An edit can arrive during either suspension, even if the user later
            // types the old text again. Only the original request may publish.
            guard token == revision, !Task.isCancelled else { return }
            matches = result.printings
            if case .name = request {
                var cards = Set<UUID>()
                for match in matches where cards.insert(match.oracleID ?? match.id).inserted {
                    expansionSeeds.insert(match.id)
                }
            }
            stale = !matches.isEmpty && result.isStale
            if matches.isEmpty { message = .noResults }
        } catch is CancellationError {
            return
        } catch CatalogError.invalidQuery {
            guard token == revision, !Task.isCancelled else { return }
            message = .invalidQuery
        } catch {
            guard token == revision, !Task.isCancelled else { return }
            message = .unavailable
        }
    }
}
