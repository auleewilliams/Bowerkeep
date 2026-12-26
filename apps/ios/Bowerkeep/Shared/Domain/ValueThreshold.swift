import Foundation

enum ValueThreshold {
    static let defaultCents: Int64 = 2_000
    enum Error: Swift.Error, Equatable { case invalidAmount }

    /// A decimal keyboard can supply a point or a comma. Reject grouping,
    /// fractions of a cent and overflow before changing the stored amount.
    static func parse(_ text: String) -> Int64? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = input.wholeMatch(of: #/([0-9]+)(?:[.,]([0-9]{1,2}))?/#) else { return nil }
        let fraction = String(parts.2 ?? "") + "00"
        return Int64(String(parts.1) + String(fraction.prefix(2)))
    }
}
