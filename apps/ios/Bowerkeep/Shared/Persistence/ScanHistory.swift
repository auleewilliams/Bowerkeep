import Foundation
import GRDB

extension AppDatabase: ScanRepository {
    func fileScan(
        _ printing: CardPrinting, finish: CardFinish, record: ScanRecord, in session: ScanContext
    ) throws -> OwnedCardCopy {
        guard printing.isSelectable else { throw InventoryError.invalidPrinting }
        return try store.write { db in
            // One stable identifier across the two tables makes repeat delivery a constraint
            // violation. A duplicate can never turn into a second physical copy.
            let copies = try Self.insertCopies(
                printing, finish: finish, condition: session.condition, to: session.destination,
                quantity: 1, firstID: record.id, deviceID: deviceID, in: db
            )
            guard let copy = copies.first else { throw InventoryError.invalidRecord }
            try Self.record(record, in: session, printingID: printing.id, deviceID: deviceID, db: db)
            return copy
        }
    }

    func deferScan(_ record: ScanRecord, in session: ScanContext) throws {
        try store.write { db in
            try Self.record(record, in: session, printingID: nil, deviceID: deviceID, db: db)
        }
    }

    private static func record(
        _ event: ScanRecord, in session: ScanContext, printingID: UUID?, deviceID: UUID, db: Database
    ) throws {
        let started = session.startedAt.timeIntervalSinceReferenceDate
        let stamp = max(started, event.recordedAt.timeIntervalSinceReferenceDate)
        let condition = session.condition.rawValue
        let destination = session.destination.deckID
        let candidates = String(decoding: try JSONEncoder().encode(event.candidates), as: UTF8.self)
        let corrected: Bool? = event.candidates.first.flatMap { first in printingID.map { $0 != first } }

        if event.resolvingDeferred {
            guard let printingID else { throw InventoryError.invalidRecord }
            // Review from the summary completes the original decision. Preserve its timestamp
            // and original latency, and reject attempts to resolve the same entry twice.
            try db.execute(sql: """
                UPDATE recognitionEvents SET outcome = 'reviewed', resolvedPrintingID = ?, corrected = ?,
                    modifiedAt = max(modifiedAt, ?), revision = \(InventoryRows.nextRevisionSQL)
                WHERE id = ? AND sessionID = ? AND outcome = 'unresolved' AND deletedAt IS NULL
                    AND EXISTS (SELECT 1 FROM scanSessions WHERE id = ? AND deckID IS ?
                        AND defaultCondition = ? AND endedAt IS NOT NULL AND deletedAt IS NULL)
                """, arguments: [
                    printingID, corrected, stamp, event.id, session.id, session.id, destination, condition
                ])
            guard db.changesCount == 1 else { throw InventoryError.invalidRecord }
            return
        }

        try db.execute(sql: """
            INSERT INTO scanSessions (id, deckID, defaultCondition, startedAt,
                createdAt, modifiedAt, revision, originDeviceID)
            VALUES (?, ?, ?, ?, ?, ?, 1, ?) ON CONFLICT(id) DO NOTHING
            """, arguments: [session.id, destination, condition, started, started, started, deviceID])
        let outcome: RecognitionEvent.Outcome = printingID == nil ? .unresolved : (event.reviewed ? .reviewed : .automatic)
        try db.execute(sql: """
            INSERT INTO recognitionEvents (id, sessionID, recordedAt, outcome, confidence, candidates,
                resolvedPrintingID, corrected, latencyMilliseconds, createdAt, modifiedAt, revision, originDeviceID)
            SELECT ?, id, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ? FROM scanSessions
            WHERE id = ? AND deckID IS ? AND defaultCondition = ? AND endedAt IS NULL AND deletedAt IS NULL
            """, arguments: [
                event.id, stamp, outcome.rawValue, event.confidence, candidates, printingID, corrected,
                event.latencyMilliseconds, stamp, stamp, deviceID, session.id, destination, condition
            ])
        guard db.changesCount == 1 else { throw InventoryError.invalidRecord }
    }

    func undoScan(_ copy: OwnedCardCopy, in sessionID: UUID) throws {
        let now = Date.now.timeIntervalSinceReferenceDate
        try store.write { db in
            // A move, edit, deletion or previous undo must never target a newer revision.
            try db.execute(sql: """
                UPDATE copies SET deletedAt = max(modifiedAt, ?), modifiedAt = max(modifiedAt, ?),
                    revision = \(InventoryRows.nextRevisionSQL)
                WHERE id = ? AND printingID = ? AND revision = ? AND deletedAt IS NULL
                """, arguments: [now, now, copy.id, copy.printingID, copy.sync.revision])
            guard db.changesCount == 1 else { throw InventoryError.missingCopy }
            try db.execute(sql: """
                UPDATE recognitionEvents SET outcome = 'cancelled', modifiedAt = max(modifiedAt, ?),
                    revision = \(InventoryRows.nextRevisionSQL)
                WHERE id = ? AND sessionID = ? AND resolvedPrintingID = ? AND deletedAt IS NULL
                    AND outcome IN ('automatic', 'reviewed')
                    AND EXISTS (SELECT 1 FROM scanSessions WHERE id = ? AND endedAt IS NULL AND deletedAt IS NULL)
                """, arguments: [now, copy.id, sessionID, copy.printingID, sessionID])
            guard db.changesCount == 1 else { throw InventoryError.invalidRecord }
        }
    }

    func endScan(_ sessionID: UUID, at date: Date) throws {
        try store.write { try Self.endScan(sessionID, at: date, in: $0) }
    }

    static func endScan(_ sessionID: UUID, at date: Date, requiringDeck deckID: UUID? = nil, in db: Database) throws {
        let stamp = date.timeIntervalSinceReferenceDate
        try db.execute(sql: """
            UPDATE scanSessions SET endedAt = max(startedAt, ?), modifiedAt = max(modifiedAt, ?),
                revision = \(InventoryRows.nextRevisionSQL)
            WHERE id = ? AND endedAt IS NULL AND deletedAt IS NULL AND (? IS NULL OR deckID = ?)
            """, arguments: [stamp, stamp, sessionID, deckID, deckID])
        guard db.changesCount == 1 else { throw InventoryError.invalidRecord }
    }
}
