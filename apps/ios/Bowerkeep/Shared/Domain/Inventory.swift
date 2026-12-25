import Foundation

enum CardFinish: String, CaseIterable, Codable, Sendable {
    case nonfoil, foil, etched
}

enum CardCondition: String, CaseIterable, Codable, Sendable {
    case nearMint, played, damaged
}

enum InventoryLocation: Hashable, Sendable {
    case collection
    case deck(UUID)

    var deckID: UUID? {
        guard case let .deck(id) = self else { return nil }
        return id
    }
}

struct CardPrinting: Identifiable, Hashable, Sendable {
    let id: UUID
    let oracleID: UUID?
    let name: String
    let setCode: String
    let setName: String
    let collectorNumber: String
    let language: String
    let typeLine: String
    let finishes: Set<CardFinish>
    let imageURL: URL?
    var releaseYear: Int?
    var frame: String?
    var faceNames: [String] = []

    /// Set codes and collector suffixes may change case. Never infer identity from them alone.
    func hasSameIdentity(as other: CardPrinting) -> Bool {
        id == other.id && language == other.language && name == other.name
            && setCode.lowercased() == other.setCode.lowercased()
            && collectorNumber.lowercased() == other.collectorNumber.lowercased()
    }
}

struct SyncMetadata: Hashable, Sendable {
    let createdAt: Date
    let modifiedAt: Date
    let deletedAt: Date?
    let revision: Int64
    let originDeviceID: UUID
}

struct OwnedCardCopy: Identifiable, Hashable, Sendable {
    let id: UUID
    let printingID: UUID
    let finish: CardFinish
    let condition: CardCondition
    let location: InventoryLocation
    let isCommander: Bool
    let sync: SyncMetadata
}

struct Deck: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let sync: SyncMetadata
}

enum CopyChange: Sendable {
    case move(InventoryLocation)
    case undoMove(to: InventoryLocation, commander: Bool)
    case edit(finish: CardFinish, condition: CardCondition)
    case commander(Bool)
    case delete
}

enum InventoryError: Error, Equatable {
    case invalidLocation
    case invalidQuantity
    case invalidDeckName
    case missingCopy
    case staleCopy
    case unsupportedFinish
    case invalidPrinting
    case invalidRecord
    case unsupportedSchema
}

struct InventoryQuery: Equatable, Sendable {
    var location: InventoryLocation?
}

struct InventoryGroup: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let printingID: UUID
        let finish: CardFinish
        let condition: CardCondition
        let location: InventoryLocation
        let isCommander: Bool
    }

    let printing: CardPrinting
    let finish: CardFinish
    let condition: CardCondition
    let location: InventoryLocation
    let isCommander: Bool
    let quantity: Int

    var id: ID {
        ID(
            printingID: printing.id, finish: finish, condition: condition,
            location: location, isCommander: isCommander
        )
    }
}
