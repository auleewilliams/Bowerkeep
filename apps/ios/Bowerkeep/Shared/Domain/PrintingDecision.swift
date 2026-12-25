import Foundation

enum PrintingDecision: Equatable, Sendable {
    case ready(CardPrinting, CardFinish)
    case chooseFinish(CardPrinting, [CardFinish])
    case review(PrintingReview)

    var reviewDetails: PrintingReview? {
        guard case let .review(review) = self else { return nil }
        return review
    }

    /// Called only after the exact evidence gate or an explicit choice by the user.
    static func confirmed(_ printing: CardPrinting) -> Self {
        let choices = CardFinish.allCases.filter(printing.finishes.contains)
        guard printing.isSelectable, let first = choices.first else {
            return .review(PrintingReview(reason: .conflictingEvidence, candidates: []))
        }
        if choices.count == 1 { return .ready(printing, first) }
        return .chooseFinish(printing, choices)
    }
}

struct PrintingReview: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case missingEvidence, conflictingEvidence, lowConfidence, ambiguous, noExactMatch, catalogue, manual
    }

    let reason: Reason
    let candidates: [PrintingCandidate]
    var isStale = false
    var warning: CatalogError?
}

struct PrintingCandidate: Identifiable, Equatable, Sendable {
    /// In descending priority. A ranking clue cannot satisfy the automatic gate.
    enum Match: CaseIterable, Sendable {
        case title, setCode, collectorNumber, year, frame, english
    }

    let printing: CardPrinting
    let matches: [Match]
    var id: UUID { printing.id }

    init(_ printing: CardPrinting, evidence: CardEvidence) {
        self.printing = printing
        var clues: [Match] = []
        if let title = evidence.title.value, printing.agrees(with: title, on: evidence.face) {
            clues.append(.title)
        }
        if evidence.setCode.value?.lowercased() == printing.setCode.lowercased() { clues.append(.setCode) }
        if evidence.collectorNumber.value?.lowercased() == printing.collectorNumber.lowercased() {
            clues.append(.collectorNumber)
        }
        if let year = evidence.copyrightYear.value {
            if year == printing.releaseYear { clues.append(.year) }
            // A fraction and an early copyright can favour an older frame in review.
            // Reprints can reproduce old frames. This never identifies a printing.
            if year < 2003, evidence.collectorNumber.sources.contains(where: { $0.text.contains("/") }),
               printing.frame == "1997" || printing.frame == "1993" {
                clues.append(.frame)
            }
        }
        if printing.language == "en" { clues.append(.english) }
        matches = clues
    }

    func precedes(_ other: Self) -> Bool {
        for clue in Match.allCases {
            let here = matches.contains(clue)
            if here != other.matches.contains(clue) { return here }
        }
        let a = printing
        let b = other.printing
        return (a.setCode, a.collectorNumber, a.id.uuidString) < (b.setCode, b.collectorNumber, b.id.uuidString)
    }
}

extension CardPrinting {
    var isSelectable: Bool {
        guard language == "en", !finishes.isEmpty,
              [name, setCode, collectorNumber].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return false }
        guard !faceNames.isEmpty else { return true }
        let faces = faceNames.map { CardTextParser.normalizedTitle($0).lowercased() }
        let canonical = CardTextParser.normalizedTitle(name).lowercased()
        return faces.count == 2 && !faces.contains("") && canonical.components(separatedBy: " // ") == faces
    }

    func agrees(with title: String, on face: OCRLine.Face) -> Bool {
        let expected = CardTextParser.normalizedTitle(title).lowercased()
        guard isSelectable, !expected.isEmpty else { return false }
        if face == .front, CardTextParser.normalizedTitle(name).lowercased() == expected { return true }
        let index = face == .front ? 0 : 1
        guard faceNames.indices.contains(index) else { return false }
        return CardTextParser.normalizedTitle(faceNames[index]).lowercased() == expected
    }
}
