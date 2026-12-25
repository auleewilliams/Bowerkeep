import Foundation

/// One destination and condition per session. The first saved event creates its session.
struct ScanContext: Sendable {
    let id: UUID
    let destination: InventoryLocation
    let condition: CardCondition
    let startedAt: Date
}

/// The persistence boundary accepts decisions only. No photo or OCR text belongs in a record.
struct ScanRecord: Sendable {
    let id: UUID
    let recordedAt: Date
    let confidence: Double?
    let candidates: [UUID]
    let latencyMilliseconds: Int?
    let reviewed: Bool
    let resolvingDeferred: Bool
}

protocol ScanRepository: CollectionRepository {
    func fileScan(
        _ printing: CardPrinting, finish: CardFinish, record: ScanRecord, in session: ScanContext
    ) async throws -> OwnedCardCopy
    func deferScan(_ record: ScanRecord, in session: ScanContext) async throws
    func undoScan(_ copy: OwnedCardCopy, in sessionID: UUID) async throws
    func endScan(_ sessionID: UUID, at date: Date) async throws
}
