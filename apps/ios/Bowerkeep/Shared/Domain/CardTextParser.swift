import Foundation

enum CardTextParser {
    static func parse(_ lines: [OCRLine], face: OCRLine.Face = .front) -> CardEvidence {
        var card = CardEvidence(face: face)
        var fragments: [OCRLine] = []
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
                // Vision may put a final digit or suffix in a separate observation.
                // Never guess its position by joining separate lines.
                if collectors.isEmpty, unmarkedEdition(text) == nil,
                   isCollectorContinuation(text.drop(while: \.isWhitespace)) || hasDetachedNumeratorPrefix(text[...]) {
                    fragments.append(line)
                }
                readEdition(text, excluding: collectors, from: line, into: &card)
                readCopyright(text, from: line, into: &card)
            }
        }
        if card.collectorNumber.state == .observed, !fragments.isEmpty {
            card.collectorNumber.flagUncertainty(from: fragments)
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

    // Without a printed separator, accept only a complete uppercase pair.
    // A pair of words inside an artist credit is not evidence of an edition.
    private static func unmarkedEdition(_ text: String) -> (code: String, language: String)? {
        guard let pair = text.wholeMatch(of: #/\s*([A-Z0-9]{3,5})\s+([A-Z]{2,3})\s*/#),
              pair.1.contains(where: \.isLetter), languages.contains(String(pair.2)) else { return nil }
        return (String(pair.1), pair.2.lowercased())
    }

    private static func readEdition(
        _ text: String, excluding collectors: [Range<String.Index>], from line: OCRLine, into card: inout CardEvidence
    ) {
        // Vision can split the language into its own observation. Keep its confidence
        // and provenance separate so it can also contradict an earlier observation.
        if let token = text.wholeMatch(of: #/\s*([A-Za-z]{2,3})\s*/#),
           languages.contains(token.1.uppercased()) {
            card.language.record(token.1.lowercased(), from: line)
            return
        }
        if let pair = unmarkedEdition(text) {
            card.setCode.record(pair.code, from: line)
            card.language.record(pair.language, from: line)
            return
        }
        // A separator can be the first visible character or follow a fraction.
        // Read each marked language independently, including conflicting ones.
        let markedLanguage = #/[•·★⋆*]\s*([A-Za-z]{2,3})(?=\s|[•·★⋆*]|$)/#
        for match in text.matches(of: markedLanguage) where languages.contains(match.1.uppercased()) {
            card.language.record(match.1.lowercased(), from: line)
        }
        let edition = #/(?:^|\s)([A-Za-z0-9]{3,5})\s*[•·★⋆*]\s*(?:([A-Za-z]{2,3})(?=\s|[•·★⋆*]|$)|$)/#
        for match in text.matches(of: edition) {
            if let language = match.2, !languages.contains(language.uppercased()) { continue }
            let range = match.1.startIndex..<match.1.endIndex
            guard match.1.contains(where: \.isLetter),
                  !collectors.contains(where: { $0.overlaps(range) }) else { continue }
            card.setCode.record(match.1.uppercased(), from: line)
        }
    }

    private static func startsWithEdition(_ text: Substring) -> Bool {
        let edition = #/([A-Za-z0-9]{3,5})\s*[•·★⋆*]\s*([A-Za-z]{2,3})(?=\s|[•·★⋆*]|$)/#
        guard let pair = text.prefixMatch(of: edition) else { return false }
        return pair.1.contains(where: \.isLetter) && languages.contains(pair.2.uppercased())
    }

    private static func hasDetachedContinuation(_ tail: Substring) -> Bool {
        guard tail.first?.isWhitespace == true else { return false }
        return isCollectorContinuation(tail.drop(while: \.isWhitespace))
    }

    private static func isCollectorContinuation(_ next: Substring) -> Bool {
        // A marked code like 40K is a separate field, even though it starts with digits.
        if startsWithEdition(next) { return false }
        // A leading star may belong to the collector even when OCR joins it to EN.
        if next.first == "★" || next.first == "†" { return true }
        if next.wholeMatch(of: #/[0-9OoIl]{1,5}[a-zA-Z★†]?\s*/#) != nil { return true }
        return next.prefixMatch(of: #/(?:[-‐‑–—]\s*)?[0-9]|[a-zA-Z](?=\s|[/•·★⋆*]|$)/#) != nil
    }

    private static func hasDetachedNumeratorPrefix(_ prefix: Substring) -> Bool {
        // OCR can split "0042/269" after 004 at whitespace or an observation boundary.
        // A copyright year is a separate field in either case.
        guard prefix.firstMatch(of: #/(?:^|\s)[0-9OoIl]{1,5}\s*$/#) != nil else { return false }
        let copyright = #/(?:©|\([cC]\))\s*[0-9]{4}(?:\s*[-‐‑–—]\s*[0-9]{4})?\s*$/#
        return prefix.firstMatch(of: copyright) == nil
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
               startsWithEdition(text[match.2.startIndex...]) {
                continue
            }
            var digits = String(match.2)
            var suffix = String(match.3)
            // A star before a language can either end the collector or mark the
            // language. Preserve the original reading and use only the base as a hint.
            let ambiguousStar = text[match.2.endIndex...].prefixMatch(
                of: #/\s*★\s*[a-zA-Z]{2,3}(?=\s|[•·★⋆*]|$)/#
            ) != nil
            if ambiguousStar { suffix = "" }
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
            let detached = match.4 == nil && hasDetachedContinuation(text[match.range.upperBound...])
            let splitNumerator = match.1 == nil && match.4 != nil
                && hasDetachedNumeratorPrefix(text[..<match.2.startIndex])
            card.collectorNumber.record(
                String(value) + suffix, from: line,
                repaired: uncertainSuffix || digits != corrected || detached || splitNumerator || ambiguousStar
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
