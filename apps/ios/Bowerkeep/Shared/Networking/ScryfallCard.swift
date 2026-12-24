import Foundation

/// Scryfall's wire representation. Database rows and domain objects use their own types.
struct ScryfallCard: Decodable, Sendable {
    struct Face: Decodable, Sendable {
        let name: String
        let imageUris: [String: String]?
        let typeLine: String?
    }

    let id: UUID
    let oracleId: UUID?
    let object: String
    let name: String
    let lang: String
    let set: String
    let setName: String
    let collectorNumber: String
    let typeLine: String?
    let finishes: [String]
    let games: [String]
    let releasedAt: String?
    let frame: String?
    let imageUris: [String: String]?
    let cardFaces: [Face]?

    func validate() throws {
        guard object == "card", lang == "en", games.contains("paper"),
              !name.isEmpty, !set.isEmpty, !setName.isEmpty, !collectorNumber.isEmpty,
              !finishes.isEmpty else {
            throw CatalogError.malformed
        }
    }
}
