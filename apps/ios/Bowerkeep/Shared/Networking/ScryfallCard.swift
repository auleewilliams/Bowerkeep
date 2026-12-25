import Foundation

/// Scryfall's wire representation. Database rows and domain objects use their own types.
struct ScryfallCard: Decodable, Sendable {
    struct Images: Decodable, Sendable {
        let preferred: URL?

        static func accepts(_ url: URL) -> Bool {
            url.scheme == "https" && url.host == "cards.scryfall.io" && url.user == nil
                && url.password == nil && url.port == nil && url.path.count > 1
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.singleValueContainer().decode([String: String].self)
            guard let raw = values["normal"] ?? values["small"] else {
                preferred = nil
                return
            }
            guard let url = URL(string: raw, encodingInvalidCharacters: false), Self.accepts(url) else {
                throw CatalogError.malformed
            }
            preferred = url
        }
    }

    struct Face: Decodable, Sendable {
        let name: String
        let imageUris: Images?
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
    let prices: ScryfallPrices?
    let games: [String]
    let releasedAt: ServiceDay?
    let frame: String?
    let imageUris: Images?
    let cardFaces: [Face]?

    private static func hasContent(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func validate() throws {
        guard object == "card", lang == "en", games.contains("paper"),
              [name, set, setName, collectorNumber].allSatisfy(Self.hasContent),
              frame.map(Self.hasContent) != false,
              (cardFaces ?? []).allSatisfy({ Self.hasContent($0.name) }),
              !finishes.isEmpty, finishes.allSatisfy({ CardFinish(rawValue: $0) != nil }) else {
            throw CatalogError.malformed
        }
        if let typeLine {
            guard Self.hasContent(typeLine) else { throw CatalogError.malformed }
        } else {
            // Separators must never turn missing or blank face types into valid metadata.
            guard let cardFaces, !cardFaces.isEmpty,
                  cardFaces.allSatisfy({ Self.hasContent($0.typeLine ?? "") }) else {
                throw CatalogError.malformed
            }
        }
    }

    func printing() throws -> CardPrinting {
        try validate()
        let faces = cardFaces ?? []
        let type = typeLine ?? faces.compactMap(\.typeLine).joined(separator: " // ")
        let printing = CardPrinting(
            id: id, oracleID: oracleId, name: name, setCode: set.uppercased(), setName: setName,
            collectorNumber: collectorNumber, language: lang, typeLine: type,
            finishes: Set(finishes.compactMap(CardFinish.init(rawValue:))),
            imageURL: imageUris?.preferred ?? faces.first?.imageUris?.preferred,
            releaseYear: releasedAt?.year, frame: frame, faceNames: faces.map(\.name)
        )
        guard printing.isSelectable else { throw CatalogError.malformed }
        return printing
    }
}
