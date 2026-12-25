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
                let collectors = readNumbers(text, from: line, into: &card)
                readEdition(text, excluding: collectors, from: line, into: &card)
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

    private static let languages: Set<String> = [
        "EN", "FR", "DE", "ES", "IT", "PT", "JA", "KO", "RU", "ZHS", "ZHT", "CS", "CT", "PH"
    ]

    private static func readEdition(
        _ text: String, excluding collectors: [Range<String.Index>], from line: OCRLine, into card: inout CardEvidence
    ) {
        // Vision can split the language into its own observation. Keep its confidence
        // and provenance separate so it can also contradict an earlier observation.
        if let token = text.wholeMatch(of: #/\s*[•·★⋆*]?\s*([A-Za-z]{2,3})\s*/#),
           languages.contains(token.1.uppercased()) {
            card.language.record(token.1.lowercased(), from: line)
            return
        }
        // Without a printed separator, accept only a complete uppercase pair.
        // A pair of words inside an artist credit is not evidence of an edition.
        if let pair = text.wholeMatch(of: #/\s*([A-Z0-9]{3,5})\s+([A-Z]{2,3})\s*/#),
           pair.1.contains(where: \.isLetter), languages.contains(String(pair.2)) {
            card.setCode.record(String(pair.1), from: line)
            card.language.record(pair.2.lowercased(), from: line)
            return
        }
        // A known language remains evidence even if the token before its
        // separator belongs to the collector number and cannot be a set.
        let edition = #/(?:^|\s)([A-Za-z0-9]{1,6})\s*[•·★⋆*]\s*(?:([A-Za-z]{2,3})(?=\s|$)|$)/#
        for match in text.matches(of: edition) {
            if let language = match.2 {
                guard languages.contains(language.uppercased()) else { continue }
                card.language.record(language.lowercased(), from: line)
            }
            let range = match.1.startIndex..<match.1.endIndex
            guard (3...5).contains(match.1.count), match.1.contains(where: \.isLetter),
                  !collectors.contains(where: { $0.overlaps(range) }) else { continue }
            card.setCode.record(match.1.uppercased(), from: line)
        }
    }

    private static func readNumbers(
        _ text: String, from line: OCRLine, into card: inout CardEvidence
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var fractionEnd: String.Index?
        // Require a complete fraction or a rarity marker. Exclude a second
        // fraction starting at the denominator and dates in a copyright notice.
        let number = #/(?:^|\s)(?:([CURMLSPT])\s+)?([0-9OoIl]{1,5})([a-zA-Z★†]?)(?:\s*/\s*([0-9]{1,5}))?(?=\s|[•·★⋆*]|$)(?!\s*/)/#
        let invalidPrefix = #/(?:/|(?:©|\([cC]\))(?:\s*[0-9]{4}\s*[-‐‑–—])?)\s*$/#
        let markedEdition = #/([A-Za-z0-9]{3,5})\s*[•·★⋆*]\s*([A-Za-z]{2,3})(?=\s|$)/#
        for match in text.matches(of: number) {
            guard match.1 != nil || match.4 != nil,
                  match.2.contains(where: \.isNumber),
                  text[..<match.range.lowerBound].firstMatch(of: invalidPrefix) == nil else { continue }
            if let total = match.4, (Int(total) ?? 0) == 0 { continue }
            // In "042/269 R 40K • EN" the rarity follows the fraction. Only a
            // marked edition may take this position. A second fraction must
            // still contribute evidence, including any disagreement.
            if let fractionEnd, match.4 == nil, match.1 != nil,
               text[fractionEnd..<match.range.lowerBound].allSatisfy(\.isWhitespace),
               let pair = text[match.2.startIndex...].prefixMatch(of: markedEdition),
               pair.1.contains(where: \.isLetter), languages.contains(pair.2.uppercased()) {
                continue
            }
            var digits = String(match.2)
            var suffix = String(match.3)
            // A trailing O or l could be a real suffix. Show it unchanged and
            // require review, even if a later read seems to resolve it to a digit.
            let uncertainSuffix = suffix.isEmpty && digits.last?.isLetter == true
                && digits.dropLast().allSatisfy(\.isNumber)
            if uncertainSuffix { suffix = String(digits.removeLast()) }
            let corrected = digits
                .replacingOccurrences(of: "O", with: "0")
                .replacingOccurrences(of: "o", with: "0")
                .replacingOccurrences(of: "I", with: "1")
                .replacingOccurrences(of: "l", with: "1")
            guard let value = Int(corrected) else { continue }
            ranges.append(match.2.startIndex..<match.3.endIndex)
            fractionEnd = match.4?.endIndex
            // A detached suffix or continuation makes the base number a hint only.
            let tail = text[match.range.upperBound...]
            let detached = match.4 == nil
                && tail.prefixMatch(of: #/\s+(?:[-‐‑–—]\s*[0-9]|[a-zA-Z★†](?=\s|$))/#) != nil
            card.collectorNumber.record(
                String(value) + suffix, from: line, repaired: uncertainSuffix || digits != corrected || detached
            )
        }
        return ranges
    }

    private static func readCopyright(_ text: String, from line: OCRLine, into card: inout CardEvidence) {
        let copyright = #/(?:©|\([cC]\))\s*([0-9]{4})(?:\s*[-‐‑–—]\s*([0-9]{4}))?(?=\s|$|[.,])(?!\s*[-‐‑–—/])/#
        for match in text.matches(of: copyright) {
            guard let start = Int(match.1), let year = Int(match.2 ?? match.1),
                  (1993...2099).contains(start), (start...2099).contains(year) else { continue }
            card.copyrightYear.record(year, from: line)
        }
    }
}
