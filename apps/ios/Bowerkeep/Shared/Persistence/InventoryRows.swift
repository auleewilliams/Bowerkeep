import Foundation
import GRDB

/// Translate database columns at the edge. Throw on bad values instead of
/// crashing on a non-optional GRDB subscript or silently changing a copy.
enum InventoryRows {
    // The largest SQLite integer is invalid in a verified backup. At the
    // preceding revision, return NULL so the NOT NULL constraint aborts the
    // entire write, including earlier moves in a deck deletion or scan Undo.
    static let nextRevisionSQL = "CASE WHEN revision < \(Int64.max - 1) THEN revision + 1 END"

    static func deck(_ row: Row) throws -> Deck {
        try Deck(id: row.decode(forColumn: "id"), name: row.decode(forColumn: "name"), sync: metadata(row))
    }

    static func copy(_ row: Row) throws -> OwnedCardCopy {
        try OwnedCardCopy(
            id: row.decode(forColumn: "id"),
            printingID: row.decode(forColumn: "printingID"),
            finish: finish(row),
            condition: condition(row),
            location: location(row),
            isCommander: row.decode(forColumn: "isCommander"),
            sync: metadata(row)
        )
    }

    static func group(_ row: Row) throws -> InventoryGroup {
        try InventoryGroup(
            printing: printing(row), finish: finish(row), condition: condition(row),
            location: location(row), isCommander: row.decode(forColumn: "isCommander"),
            quantity: row.decode(forColumn: "quantity")
        )
    }

    static func printing(_ row: Row) throws -> CardPrinting {
        let url: String? = try row.decode(forColumn: "imageURL")
        let finishes: String = try row.decode(forColumn: "finishes")
        let faces: String = try row.decode(forColumn: "faceNames")
        return try CardPrinting(
            id: row.decode(forColumn: "id"),
            oracleID: row.decode(forColumn: "oracleID"),
            name: row.decode(forColumn: "name"),
            setCode: row.decode(forColumn: "setCode"),
            setName: row.decode(forColumn: "setName"),
            collectorNumber: row.decode(forColumn: "collectorNumber"),
            language: row.decode(forColumn: "language"),
            typeLine: row.decode(forColumn: "typeLine"),
            finishes: JSONDecoder().decode(Set<CardFinish>.self, from: Data(finishes.utf8)),
            imageURL: url.flatMap { URL(string: $0) },
            releaseYear: row.decode(forColumn: "releaseYear"),
            frame: row.decode(forColumn: "frame"),
            faceNames: JSONDecoder().decode([String].self, from: Data(faces.utf8))
        )
    }

    static func printing(id: UUID, in db: Database) throws -> CardPrinting {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM printings WHERE id = ?", arguments: [id]) else {
            throw InventoryError.invalidPrinting
        }
        return try printing(row)
    }

    static func validatePrinting(_ card: CardPrinting) throws {
        guard card.language == "en", !card.name.isEmpty, !card.setCode.isEmpty,
              !card.collectorNumber.isEmpty, !card.finishes.isEmpty else {
            throw InventoryError.invalidPrinting
        }
    }

    static func insertPrinting(_ card: CardPrinting, in db: Database, cachedAt: Date? = nil) throws {
        try validatePrinting(card)
        if cachedAt != nil,
           let row = try Row.fetchOne(db, sql: "SELECT * FROM printings WHERE id = ?", arguments: [card.id]) {
            let old = try printing(row)
            guard old.hasSameIdentity(as: card),
                  old.oracleID == nil || old.oracleID == card.oracleID,
                  old.finishes.isSubset(of: card.finishes) else {
                throw CatalogError.malformed
            }
        }
        let finishes = CardFinish.allCases.filter(card.finishes.contains)
        let finishJSON = String(decoding: try JSONEncoder().encode(finishes), as: UTF8.self)
        let faceJSON = String(decoding: try JSONEncoder().encode(card.faceNames), as: UTF8.self)
        try db.execute(sql: """
            INSERT INTO printings (id, oracleID, name, setCode, setName, collectorNumber, language,
                typeLine, finishes, imageURL, releaseYear, frame, faceNames, cachedAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                setCode = excluded.setCode, collectorNumber = excluded.collectorNumber,
                oracleID = excluded.oracleID, setName = excluded.setName, typeLine = excluded.typeLine,
                finishes = excluded.finishes, imageURL = excluded.imageURL, releaseYear = excluded.releaseYear,
                frame = excluded.frame, faceNames = excluded.faceNames, cachedAt = excluded.cachedAt
            WHERE excluded.cachedAt IS NOT NULL
            """, arguments: [
                card.id, card.oracleID, card.name, card.setCode, card.setName, card.collectorNumber,
                card.language, card.typeLine, finishJSON, card.imageURL?.absoluteString, card.releaseYear,
                card.frame, faceJSON, cachedAt?.timeIntervalSinceReferenceDate
            ])
    }

    private static func location(_ row: Row) throws -> InventoryLocation {
        let id: UUID? = try row.decode(forColumn: "deckID")
        return id.map(InventoryLocation.deck) ?? .collection
    }

    private static func finish(_ row: Row) throws -> CardFinish {
        guard let value = CardFinish(rawValue: try row.decode(forColumn: "finish")) else {
            throw InventoryError.invalidRecord
        }
        return value
    }

    private static func condition(_ row: Row) throws -> CardCondition {
        guard let value = CardCondition(rawValue: try row.decode(forColumn: "condition")) else {
            throw InventoryError.invalidRecord
        }
        return value
    }

    private static func metadata(_ row: Row) throws -> SyncMetadata {
        let deleted: Double? = try row.decode(forColumn: "deletedAt")
        return try SyncMetadata(
            createdAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "createdAt")),
            modifiedAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "modifiedAt")),
            deletedAt: deleted.map { Date(timeIntervalSinceReferenceDate: $0) },
            revision: row.decode(forColumn: "revision"),
            originDeviceID: row.decode(forColumn: "originDeviceID")
        )
    }
}
