import Foundation

protocol DeckListing: Sendable {
    func decks(includeDeleted: Bool) async throws -> [Deck]
}

protocol CollectionRepository: DeckListing {
    func add(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition,
        to location: InventoryLocation, quantity: Int
    ) async throws -> [OwnedCardCopy]
    func update(_ id: UUID, _ change: CopyChange) async throws -> OwnedCardCopy
    func update(_ id: UUID, _ change: CopyChange, matchingRevision: Int64?) async throws -> OwnedCardCopy
    func copies(of printingID: UUID?, includeDeleted: Bool) async throws -> [OwnedCardCopy]
    func groups(matching query: InventoryQuery) async throws -> [InventoryGroup]
    func inventorySnapshot(
        includingCopiesOf printingID: UUID?
    ) async throws -> (groups: [InventoryGroup], decks: [Deck], copies: [OwnedCardCopy])
    func createDeck(named name: String) async throws -> Deck
    func deleteDeck(_ id: UUID) async throws
}

protocol SettingsRepository: Sendable {
    func defaultCondition() async throws -> CardCondition
    func setDefaultCondition(_ condition: CardCondition) async throws
    func valueThreshold() async throws -> Int64
    func setValueThreshold(_ cents: Int64) async throws
}

protocol CollectionCSVExporting: Sendable {
    func collectionCSV(at date: Date) async throws -> Data
}

enum CatalogError: Error, Equatable {
    case invalidQuery
    case notFound
    case malformed
    case throttled
    case unavailable
}

struct CatalogResult: Equatable, Sendable {
    let printings: [CardPrinting]
    let isStale: Bool
    var warning: CatalogError?
}

protocol CardCatalog: Sendable {
    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult
    func fuzzy(name: String) async throws -> CatalogResult
    func batch(ids: [UUID]) async throws -> CatalogResult
}

/// Only an exact catalogue printing can supply artwork. No camera data enters this service.
protocol ArtworkProviding: Sendable {
    func artwork(for printing: CardPrinting) async -> Data?
}

protocol PrintingCatalog: CardCatalog {
    func allPrintings(of printing: CardPrinting) async throws -> CatalogResult
}

protocol CardRecognizer<Input, Resolution>: Sendable {
    associatedtype Input: Sendable
    associatedtype Resolution: Sendable

    func recognize(_ input: Input) async throws -> Resolution
}

struct ScanSession: Identifiable, Hashable, Sendable {
    let id: UUID
    let destination: InventoryLocation
    let defaultCondition: CardCondition
    let startedAt: Date
    let endedAt: Date?
    let sync: SyncMetadata
}

/// Recognition history carries decisions only. Camera data never crosses this boundary.
struct RecognitionEvent: Identifiable, Hashable, Sendable {
    enum Outcome: String, Sendable {
        case automatic, reviewed, unresolved, cancelled
    }

    let id: UUID
    let sessionID: UUID
    let recordedAt: Date
    let outcome: Outcome
    let confidence: Double?
    let candidates: [UUID]
    let resolvedPrintingID: UUID?
    let corrected: Bool?
    let latencyMilliseconds: Int?
    let sync: SyncMetadata
}

struct PriceRecord: Hashable, Sendable {
    let printingID: UUID
    let finish: CardFinish
    let usdMinorUnits: Int64?
    let retrievedAt: Date
    let source: String
    let currency = "USD"
}

struct ExchangeRate: Equatable, Sendable {
    let audPerUSD: Decimal
    let effectiveAt: Date
    let retrievedAt: Date
    let source: String
}

protocol ExchangeRateProvider: Sendable {
    /// A successful lookup reads or updates the same daily cache used by market snapshots.
    func usdToAUD(allowExpensive: Bool, generation: UUID?) async throws -> ExchangeRate
}

extension ExchangeRateProvider {
    func usdToAUD() async throws -> ExchangeRate {
        try await usdToAUD(allowExpensive: true, generation: nil)
    }
}

struct BackupInspection: Identifiable, Equatable, Sendable {
    let id: UUID
    let schemaVersion: Int
    let copies: Int
    let decks: Int
}

struct BackupReceipt: Codable, Equatable, Sendable {
    let createdAt: Date
    let copies: Int
}

protocol BackupService: Sendable {
    func createBackup() async throws -> URL
    func finishSharing(_ url: URL, completed: Bool) async throws -> BackupReceipt?
    func lastBackup() async throws -> BackupReceipt?
    func inspect(_ url: URL) async throws -> BackupInspection
    func restore(_ inspection: BackupInspection) async throws
    func discardInspection(_ inspection: BackupInspection) async
}
