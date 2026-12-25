import Foundation

/// Catalogue release dates and ECB observation dates are whole Gregorian days.
struct ServiceDay: Decodable, Sendable {
    let year: Int
    let date: Date

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let fields = raw.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#),
              let year = Int(fields.1), let month = Int(fields.2), let day = Int(fields.3),
              year > 0 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format")
        }
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid calendar date")
        }
        self.year = year
        self.date = date
    }
}
