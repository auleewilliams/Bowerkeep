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
              !finishes.isEmpty, finishes.allSatisfy({ CardFinish(rawValue: $0) != nil }) else {
            throw CatalogError.malformed
        }
    }

    func printing() throws -> CardPrinting {
        try validate()
        let faces = cardFaces ?? []
        let type = typeLine ?? faces.compactMap(\.typeLine).joined(separator: " // ")
        guard !type.isEmpty else { throw CatalogError.malformed }
        return CardPrinting(
            id: id, oracleID: oracleId, name: name, setCode: set.uppercased(), setName: setName,
            collectorNumber: collectorNumber, language: lang, typeLine: type,
            finishes: Set(finishes.compactMap(CardFinish.init(rawValue:))), imageURL: frontImage,
            releaseYear: releasedAt.flatMap { Int($0.prefix(4)) }, frame: frame, faceNames: faces.map(\.name)
        )
    }

    private var frontImage: URL? {
        let images = imageUris ?? cardFaces?.first?.imageUris
        guard let raw = images?["normal"] ?? images?["small"], let url = URL(string: raw),
              url.scheme == "https", url.host == "cards.scryfall.io", url.user == nil,
              url.password == nil, url.port == nil else { return nil }
        return url
    }
}
