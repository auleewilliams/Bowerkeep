import Foundation

enum CollectionText {
    /// Split whole dollars from the remainder before formatting to retain all 64 bits.
    static func aud(_ cents: Int64?, prefix: Bool = true) -> String {
        guard let cents, cents >= 0 else { return "—" }
        let dollars = (cents / 100).formatted(.number.locale(Locale(identifier: "en_AU")))
        let fraction = cents % 100
        return (prefix ? "A$" : "") + "\(dollars).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    static func thresholdLabel(_ cents: Int64) -> String {
        let value = aud(cents)
        return value.hasSuffix(".00") ? String(value.dropLast(3)) : value
    }
}
