import Foundation

enum CardTextParser {
    static func parse(_ lines: [OCRLine], face: OCRLine.Face = .front) -> CardEvidence {
        var card = CardEvidence(face: face)
        for line in lines where line.face == face {
            guard line.confidence.isFinite, (0...1).contains(line.confidence) else { continue }
            switch line.region {
            case .title:
                for segment in line.text.split(whereSeparator: \.isNewline) {
                    let name = normalizedTitle(String(segment))
                    if !name.isEmpty { card.title.record(name, from: line) }
                }
            case .footer:
                let text = normalizeWidth(line.text)
                readEdition(text, from: line, into: &card)
                readNumbers(text, from: line, into: &card)
                readCopyright(text, from: line, into: &card)
            }
        }
        return card
    }

    static func normalizedTitle(_ text: String) -> String {
        let normalized = normalizeWidth(text)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "//", with: " // ")
        return normalized.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func normalizeWidth(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    private static func readEdition(_ text: String, from line: OCRLine, into card: inout CardEvidence) {
        // The dot or star separates set and language. Neither it nor the stamp selects a finish.
        // When OCR omits the separator, require a recognized language token after the code.
        let edition = #/(?:^|\s)([A-Z0-9]{3,5})(?:\s*[•·★⋆*]\s*|\s+)(EN|FR|DE|ES|IT|PT|JA|KO|RU|ZHS|ZHT|CS|CT|PH)(?=\s|$)/#
        for match in text.uppercased().matches(of: edition) {
            let code = String(match.1)
            guard code.contains(where: \.isLetter) else { continue }
            card.setCode.record(code, from: line)
            card.language.record(match.2.lowercased(), from: line)
        }
    }

    private static func readNumbers(_ text: String, from line: OCRLine, into card: inout CardEvidence) {
        // Require a complete fraction or a rarity marker. A freestanding year, artist credit
        // or partial match inside a damaged token must never become a collector number.
        let number = #/(?:^|\s)(?:([CURMLSPT])\s+)?([0-9OoIl]{1,5})([a-zA-Z★†]?)(?:\s*/\s*([0-9]{1,5}))?(?=\s|$)(?!\s*/)/#
        for match in text.matches(of: number) {
            guard match.1 != nil || match.4 != nil,
                  match.2.contains(where: \.isNumber) else { continue }
            if let total = match.4, (Int(total) ?? 0) == 0 { continue }
            let digits = String(match.2)
            let corrected = digits
                .replacingOccurrences(of: "O", with: "0")
                .replacingOccurrences(of: "o", with: "0")
                .replacingOccurrences(of: "I", with: "1")
                .replacingOccurrences(of: "l", with: "1")
            guard let value = Int(corrected) else { continue }
            card.collectorNumber.record(
                String(value) + String(match.3), from: line, repaired: digits != corrected
            )
        }
    }

    private static func readCopyright(_ text: String, from line: OCRLine, into card: inout CardEvidence) {
        let copyright = #/(?:©|\([cC]\))\s*([0-9]{4})(?:\s*[-‐‑–—]\s*([0-9]{4}))?(?=\s|$|[.,])(?!\s*[-‐‑–—])/#
        for match in text.matches(of: copyright) {
            guard let start = Int(match.1), let year = Int(match.2 ?? match.1),
                  (1993...2099).contains(start), (start...2099).contains(year) else { continue }
            card.copyrightYear.record(year, from: line)
        }
    }
}
