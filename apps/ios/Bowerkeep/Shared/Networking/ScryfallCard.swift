import Foundation

/// Scryfall's wire representation. Database rows and domain objects use their own types.
struct ScryfallCard: Decodable, Sendable {
    /// A supplied date must describe a real calendar day before its year can
    /// contribute evidence to printing resolution.
    struct ReleaseDate: Decodable, Sendable {
        let year: Int

        init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            guard let fields = raw.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#),
                  let year = Int(fields.1), let month = Int(fields.2), let day = Int(fields.3),
                  DateComponents(year: year, month: month, day: day).isValidDate(in: calendar) else {
                throw CatalogError.malformed
            }
            self.year = year
        }
    }

    struct Images: Decodable, Sendable {
        let preferred: URL?

        init(from decoder: any Decoder) throws {
            let values = try decoder.singleValueContainer().decode([String: String].self)
            guard let raw = values["normal"] ?? values["small"] else {
                preferred = nil
                return
            }
            guard let url = URL(string: raw, encodingInvalidCharacters: false),
                  url.scheme == "https", url.host == "cards.scryfall.io",
                  url.user == nil, url.password == nil, url.port == nil, url.path.count > 1 else {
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
    let games: [String]
    let releasedAt: ReleaseDate?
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
        return CardPrinting(
            id: id, oracleID: oracleId, name: name, setCode: set.uppercased(), setName: setName,
            collectorNumber: collectorNumber, language: lang, typeLine: type,
            finishes: Set(finishes.compactMap(CardFinish.init(rawValue:))),
            imageURL: imageUris?.preferred ?? faces.first?.imageUris?.preferred,
            releaseYear: releasedAt?.year, frame: frame, faceNames: faces.map(\.name)
        )
    }
}
