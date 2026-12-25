import Foundation
import Testing
@testable import Bowerkeep

/// Synthetic text only. Each input line comes from one crop on one side of a card.
@Suite(.timeLimit(.minutes(1)))
struct CardTextParserTests {
    struct Example: Sendable {
        let raw: String
        let normalized: String
    }

    @Test(arguments: [
        Example(raw: " \t River\u{00a0}  Gate \n", normalized: "River Gate"),
        Example(raw: "Dreamer’s Debt, Part II", normalized: "Dreamer's Debt, Part II"),
        Example(raw: "Spiral‑Wing", normalized: "Spiral-Wing"),
        Example(raw: "Tide//Turn", normalized: "Tide // Turn"),
        Example(raw: "Áine, Keeper of 0 & 1!", normalized: "Áine, Keeper of 0 & 1!"),
        Example(raw: "One + One: X?", normalized: "One + One: X?"),
        Example(raw: "The “Last” Lamp", normalized: "The \"Last\" Lamp")
    ])
    func titlesPreserveMeaningfulPunctuation(_ example: Example) {
        let line = OCRLine(.title, example.raw, confidence: 0.91)
        let title = CardTextParser.parse([line]).title
        #expect(title.value == example.normalized)
        #expect(title.confidence == 0.91)
        #expect(title.sources == [line])
        #expect(!title.needsReview)
    }

    @Test func modernFractionKeepsConfidenceAndOriginForEveryField() {
        let lines = [
            OCRLine(.title, "  Aster’s Map ", confidence: 0.99),
            OCRLine(.footer, "042/269 R", confidence: 0.82),
            OCRLine(.footer, "TX1 • EN   Sample Artist", confidence: 0.87),
            OCRLine(.footer, "™ & © 2021 Example Studio", confidence: 0.74)
        ]
        let card = CardTextParser.parse(lines)
        #expect(card == CardTextParser.parse(lines))
        #expect(card.title.value == "Aster's Map")
        #expect(card.title.sources == [lines[0]])
        #expect(card.title.confidence == 0.99)
        #expect(card.collectorNumber.value == "42")
        #expect(card.collectorNumber.sources == [lines[1]])
        #expect(card.collectorNumber.confidence == 0.82)
        #expect(card.setCode.value == "TX1")
        #expect(card.setCode.confidence == 0.87)
        #expect(card.setCode.sources == [lines[2]])
        #expect(card.language.value == "en")
        #expect(card.language.confidence == 0.87)
        #expect(card.language.sources == [lines[2]])
        #expect(card.copyrightYear.value == 2021)
        #expect(card.copyrightYear.confidence == 0.74)
        #expect(card.copyrightYear.sources == [lines[3]])
    }

    @Test(arguments: [
        Example(raw: "R 0021", normalized: "21"),
        Example(raw: "U 0042a", normalized: "42a"),
        Example(raw: "001b/250 M", normalized: "1b"),
        Example(raw: "221/180 R", normalized: "221"),
        Example(raw: "P 0099★", normalized: "99★"),
        Example(raw: "M 0007†", normalized: "7†"),
        Example(raw: "S 0033s", normalized: "33s"),
        Example(raw: "000/120 C", normalized: "0"),
        Example(raw: "R ０１２３", normalized: "123")
    ])
    func collectorSyntaxSurvivesPaddingAndFrameChanges(_ example: Example) {
        let line = OCRLine(.footer, example.raw, confidence: 0.96)
        let number = CardTextParser.parse([line]).collectorNumber
        #expect(number.value == example.normalized)
        #expect(number.sources == [line])
        #expect(!number.needsReview)
    }

    @Test func oldFrameKeepsOnlyWhatWasPrinted() {
        let card = CardTextParser.parse([
            OCRLine(.title, "Quiet Waters", confidence: 0.94),
            OCRLine(.footer, "©1993–2001 Example Studio  007/143", confidence: 0.77)
        ])
        #expect(card.title.value == "Quiet Waters")
        #expect(card.copyrightYear.value == 2001)
        #expect(card.collectorNumber.value == "7")
        #expect(card.setCode.state == .missing)
        #expect(card.setCode.confidence == nil)
        #expect(card.language.state == .missing)
        #expect(card.language.sources.isEmpty)
        let earlier = CardTextParser.parse([OCRLine(.footer, "© 1995 Example Studio", confidence: 1)])
        #expect(earlier.copyrightYear.value == 1995)
        #expect(earlier.collectorNumber.state == .missing)
        #expect(earlier.title.state == .missing)
    }

    @Test(arguments: ["PRM1★EN", "prm1 · en", "PRM1 EN", "PRM1 • EN ✧ ETCHED"])
    func promoAndFinishMarksDoNotBecomePartOfTheSetOrCollectorNumber(_ footer: String) {
        let card = CardTextParser.parse([
            OCRLine(.footer, "P 0248s", confidence: 0.93),
            OCRLine(.footer, footer, confidence: 0.95)
        ])
        #expect(card.setCode.value == "PRM1")
        #expect(card.language.value == "en")
        #expect(card.collectorNumber.value == "248s")
        #expect(card.copyrightYear.state == .missing)
    }

    @Test func commonDigitConfusionsAreOnlyHintsAndNeverIncreaseConfidence() {
        let card = CardTextParser.parse([
            OCRLine(.title, "I0, the Lost", confidence: 0.99),
            OCRLine(.footer, "O1l/270 C", confidence: 0.98),
            OCRLine(.footer, "I0X • EN", confidence: 0.97)
        ])
        #expect(card.title.value == "I0, the Lost")
        #expect(card.setCode.value == "I0X")
        #expect(card.collectorNumber.value == "11")
        #expect(card.collectorNumber.needsReview)
        #expect(card.collectorNumber.confidence == 0.98)
    }

    @Test func incompatibleFacesNeverSupplyEachOthersMissingEvidence() {
        let lines = [
            OCRLine(.title, "Day Breaks", confidence: 0.97, face: .front),
            OCRLine(.footer, "R 0040", confidence: 0.91, face: .front),
            OCRLine(.title, "Night Falls", confidence: 0.98, face: .back),
            OCRLine(.footer, "TST • EN", confidence: 0.99, face: .back),
            OCRLine(.footer, "© 2024", confidence: 1, face: .back)
        ]
        let front = CardTextParser.parse(lines, face: .front)
        let back = CardTextParser.parse(lines, face: .back)
        #expect(front.face == .front)
        #expect(front.title.value == "Day Breaks")
        #expect(front.collectorNumber.value == "40")
        #expect(front.setCode.state == .missing)
        #expect(front.language.state == .missing)
        #expect(front.copyrightYear.state == .missing)
        #expect(back.face == .back)
        #expect(back.title.value == "Night Falls")
        #expect(back.setCode.value == "TST")
        #expect(back.collectorNumber.state == .missing)
        #expect(back.language.sources == [lines[3]])
    }

    @Test func conflictingReadsRemainVisibleWithNoWinningGuess() {
        let lines = [
            OCRLine(.title, "Paper Wind", confidence: 0.99),
            OCRLine(.title, "Paper Wing", confidence: 0.72),
            OCRLine(.footer, "TST • EN", confidence: 0.96),
            OCRLine(.footer, "TX1 • FR", confidence: 0.64),
            OCRLine(.footer, "034/200 U", confidence: 0.84),
            OCRLine(.footer, "084/200 U", confidence: 0.91),
            OCRLine(.footer, "© 2011", confidence: 0.99),
            OCRLine(.footer, "© 2024", confidence: 0.96)
        ]
        let card = CardTextParser.parse(lines)
        #expect(card.title.state == .conflict)
        #expect(card.title.value == nil)
        #expect(card.title.confidence == nil)
        #expect(card.setCode.state == .conflict)
        #expect(card.setCode.sources == [lines[2], lines[3]])
        #expect(card.language.state == .conflict)
        #expect(card.collectorNumber.state == .conflict)
        #expect(card.collectorNumber.needsReview)
        #expect(card.copyrightYear.state == .conflict)
    }

    @Test func matchingEvidenceRetainsTheWeakestConfidence() {
        let lines = [
            OCRLine(.footer, "018/250 R", confidence: 0.97),
            OCRLine(.footer, "R 0018", confidence: 0.76),
            OCRLine(.footer, "X01 • JA", confidence: 0.92)
        ]
        let card = CardTextParser.parse(lines)
        #expect(card.collectorNumber.value == "18")
        #expect(card.collectorNumber.confidence == 0.76)
        #expect(card.collectorNumber.sources == Array(lines.prefix(2)))
        #expect(card.language.value == "ja")
    }

    @Test(arguments: ["", "  ", "© 2023", "1/2/3", "123/0", "5/9999?", "R 0123/XYZ",
                      "R 12.34", "R 0001-2", "R 0012AB", "2018 Example Studio", "2020", "R IIOO"])
    func unrelatedOrBrokenNumbersDoNotBecomeCollectorEvidence(_ input: String) {
        let card = CardTextParser.parse([OCRLine(.footer, input, confidence: 1)])
        #expect(card.collectorNumber.state == .missing)
    }

    @Test func invalidConfidenceEmptyAndMisplacedFieldsAreDiscarded() {
        var lines = [Double.nan, .infinity, -0.01, 1.01].flatMap { score in
            [OCRLine(.title, "River Gate", confidence: score),
             OCRLine(.footer, "TST • EN", confidence: score),
             OCRLine(.footer, "019/234", confidence: score)]
        }
        lines += [
            OCRLine(.title, "  \n\t", confidence: 1),
            OCRLine(.footer, "Illus. Sample Artist", confidence: 0.95),
            OCRLine(.footer, "1999 | 2024", confidence: 1)
        ]
        let empty = CardTextParser.parse([])
        #expect(CardTextParser.parse(lines) == empty)
        let titleOnly = CardTextParser.parse([OCRLine(.title, "TST • EN", confidence: 1)])
        #expect(titleOnly.setCode.state == .missing)
        #expect(titleOnly.language.state == .missing)
    }

    @Test(arguments: ["R 0042 / 269 / 300", "12 / 13 / 14", "© 1993 / 2024", "(c) 1999/2000",
                      "© 1993 – 2001 / 2002", "(C) 1993 - 2024/300",
                      "R 0123 / XYZ", "R 0001 / 12  /  42", "23/045 / 300"])
    func aBrokenFractionOrCopyrightDateCannotSupplyACollectorNumber(_ raw: String) {
        let card = CardTextParser.parse([OCRLine(.footer, raw, confidence: 1)])
        #expect(card.collectorNumber.state == .missing)
        #expect(card.collectorNumber.needsReview)
    }

    @Test func oneTokenCannotSupplyBothCollectorAndSet() {
        let card = CardTextParser.parse([OCRLine(.footer, "P 248s • EN", confidence: 0.98)])
        #expect(card.collectorNumber.value == "248s")
        #expect(card.setCode.state == .missing)
        let realCode = CardTextParser.parse([OCRLine(.footer, "R 0042 40K • EN", confidence: 0.97)])
        #expect(realCode.setCode.value == "40K")
        #expect(realCode.collectorNumber.value == "42")
        let suffix = CardTextParser.parse([OCRLine(.footer, "P 022a/245 M TST • EN", confidence: 0.98)])
        #expect(suffix.setCode.value == "TST")
        #expect(suffix.collectorNumber.value == "22a")
    }

    @Test(arguments: ["042/269 R 40K • EN", "042/269 R 40K★EN", "042/269 R\n40K · EN"])
    func aFractionAndRarityCannotConsumeTheFollowingNumericSet(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.93)
        let card = CardTextParser.parse([source])
        #expect(card.collectorNumber.value == "42")
        #expect(card.collectorNumber.sources == [source])
        #expect(card.setCode.value == "40K")
        #expect(card.setCode.sources == [source])
        #expect(card.language.value == "en")
    }

    @Test(arguments: ["P 248s•EN", "P 248s★EN", "P 248s· EN"])
    func aCollectorTouchingASeparatorCannotBecomeAnEdition(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.99)
        let number = OCRLine(.footer, "P 248s", confidence: 0.97)
        let single = CardTextParser.parse([source])
        #expect(single.collectorNumber.value == "248s")
        #expect(single.setCode.state == .missing)
        let combined = CardTextParser.parse([source, number])
        #expect(combined.collectorNumber.sources == [source, number])
        #expect(combined.setCode.state == .missing)
    }

    @Test(arguments: ["P 0248s • FR", "P 0248s•fr", "P 0248s★FR", "R 0042 · FR"])
    func aLanguageBesideACollectorCannotHideAConflictingReading(_ raw: String) {
        let edition = OCRLine(.footer, "TST • EN", confidence: 0.99)
        let other = OCRLine(.footer, raw, confidence: 0.86)
        let isolated = CardTextParser.parse([other])
        #expect(isolated.setCode.state == .missing)
        #expect(isolated.language.value == "fr")
        #expect(isolated.language.sources == [other])
        #expect(isolated.language.confidence == 0.86)
        let combined = CardTextParser.parse([edition, other])
        #expect(combined.setCode.value == "TST")
        #expect(combined.setCode.sources == [edition])
        #expect(combined.language.state == .conflict)
        #expect(combined.language.sources == [edition, other])
        #expect(combined.language.needsReview)
    }

    @Test func twoDifferentFractionsOnOneLineRemainConflicting() {
        let card = CardTextParser.parse([OCRLine(.footer, "042/269 R 031/269 U", confidence: 0.96)])
        #expect(card.collectorNumber.state == .conflict)
        #expect(card.collectorNumber.value == nil)
        #expect(card.collectorNumber.needsReview)
    }

    @Test(arguments: ["042/269 • FR", "042/269·fr Sample Artist", "• FR Sample Artist",
                      "P 0099† ★ FR Sample Artist", "TST • EN • FR Sample Artist"])
    func markedLanguageConflictsSurviveCroppedAndJoinedFooters(_ raw: String) {
        let title = OCRLine(.title, "Aster’s Map", confidence: 0.99)
        let english = OCRLine(.footer, "TST • EN", confidence: 0.98)
        let other = OCRLine(.footer, raw, confidence: 0.97)
        let card = CardTextParser.parse([title, english, other])
        #expect(card.language.state == .conflict)
        #expect(card.language.confidence == nil)
        #expect(card.language.sources.first == english)
        #expect(card.language.sources.last == other)
        #expect(card.language.needsReview)
    }

    @Test(arguments: ["U 0042 a/269", "R 004 2", "R 0 042", "P 0248 s•EN",
                      "P 0099★ EN", "P 0099★EN", "P 0099★fr Sample Artist", "R 004 2/269"])
    func splitAndAmbiguousCollectorsCannotBeTrustedEvenWithAnExactTitleAndSet(_ raw: String) {
        let title = OCRLine(.title, "Aster’s Map", confidence: 0.99)
        let set = OCRLine(.footer, "TST • EN", confidence: 0.99)
        let other = OCRLine(.footer, raw, confidence: 0.99)
        let card = CardTextParser.parse([title, set, other])
        #expect(!card.title.needsReview)
        #expect(card.setCode.value == "TST")
        #expect(card.collectorNumber.needsReview)
    }

    @Test(arguments: ["P 0099★EN", "P 0099★ EN", "P 0099 ★EN", "P 0099 ★ EN"])
    func spacingAroundAnAmbiguousStarCannotChangeTheCollectorHint(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.99)
        let card = CardTextParser.parse([source])
        #expect(card.collectorNumber.value == "99")
        #expect(card.collectorNumber.sources == [source])
        #expect(card.collectorNumber.needsReview)
        #expect(card.language.value == "en")
        #expect(card.language.sources == [source])
    }

    @Test(arguments: ["004 2/269 R", "0 042a/269 U", "TST • EN 004 2/269", "00\n42/269 M"])
    func aSplitNumeratorCannotLeaveATrustedTrailingFraction(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.99)
        let number = CardTextParser.parse([source]).collectorNumber
        #expect(number.needsReview)
        #expect(number.sources == [source])
    }

    @Test(arguments: ["© 2024 042/269 R", "© 1993 – 2024 042/269 R", "(c) 2024 042/269"])
    func aCopyrightDateIsSeparateFromTheNextCompleteFraction(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.99)
        let card = CardTextParser.parse([source])
        #expect(card.copyrightYear.value == 2024)
        #expect(card.collectorNumber.value == "42")
        #expect(!card.collectorNumber.needsReview)
    }

    @Test(arguments: ["R 0042 40K • EN", "R 0042 40K★EN", "R 0042 TX1 • EN"])
    func anIndependentMarkedSetKeepsAClearCollectorIntact(_ raw: String) {
        let source = OCRLine(.footer, raw, confidence: 0.96)
        let card = CardTextParser.parse([source])
        #expect(card.collectorNumber.value == "42")
        #expect(!card.collectorNumber.needsReview)
        #expect(card.setCode.value == (raw.contains("40K") ? "40K" : "TX1"))
        #expect(card.language.sources == [source])
    }

    @Test(arguments: ["© 1993 / 2024", "© 1993/2024", "(c) 1993 – 2001 / 2002"])
    func aBrokenDateDoesNotSupplyATrustedCopyrightYear(_ raw: String) {
        let card = CardTextParser.parse([OCRLine(.footer, raw, confidence: 1)])
        #expect(card.copyrightYear.state == .missing)
        #expect(card.copyrightYear.confidence == nil)
    }

    @Test(arguments: ["R 0001 - 2", "M 0041 – 2", "P 0248 s", "U 0042 a"])
    func aDetachedNumberOrSuffixCannotLeaveATrustedBaseNumber(_ raw: String) {
        let card = CardTextParser.parse([OCRLine(.footer, raw, confidence: 0.99)])
        #expect(card.collectorNumber.needsReview)
    }

    @Test(arguments: ["Illus. Yan En Li", "Illus. Ana de Silva", "ANA DE SILVA",
                      "© 2024 Fan En Studio", "Sketch by Ben It"])
    func artistCreditsCannotSupplyACodeAndLanguage(_ credit: String) {
        let card = CardTextParser.parse([OCRLine(.footer, credit, confidence: 1)])
        #expect(card.setCode.state == .missing)
        #expect(card.language.state == .missing)
    }

    @Test(arguments: ["o", "l", "I", "O"])
    func ambiguousLetterSuffixesRemainVisibleAndRequireReview(_ suffix: String) {
        let letter = OCRLine(.footer, "R 001\(suffix)", confidence: 0.97)
        let digit = OCRLine(.footer, "R 0010", confidence: 1)
        let evidence = CardTextParser.parse([letter]).collectorNumber
        #expect(evidence.value == "1\(suffix)")
        #expect(evidence.needsReview)
        let conflict = CardTextParser.parse([letter, digit]).collectorNumber
        #expect(conflict.state == .conflict)
        #expect(conflict.sources == [letter, digit])
    }

    @Test func separateFooterObservationsPreserveProvenanceAndConflictingLanguage() {
        let set = OCRLine(.footer, "TST •", confidence: 0.86)
        let language = OCRLine(.footer, "EN", confidence: 0.94)
        let card = CardTextParser.parse([set, language])
        #expect(card.setCode.value == "TST")
        #expect(card.setCode.sources == [set])
        #expect(card.language.value == "en")
        #expect(card.language.sources == [language])
        let conflicting = CardTextParser.parse([
            OCRLine(.footer, "TST • EN", confidence: 1),
            OCRLine(.footer, "FR", confidence: 0.89)
        ])
        #expect(conflicting.language.state == .conflict)
    }

    @Test(arguments: ["• FR", "fr", "★fr", " · Fr "])
    func anIsolatedLanguageDisagreementSurvivesCaseAndSeparatorChanges(_ raw: String) {
        let edition = OCRLine(.footer, "TST • EN", confidence: 0.99)
        let other = OCRLine(.footer, raw, confidence: 0.86)
        let result = CardTextParser.parse([edition, other])
        #expect(result.language.state == .conflict)
        #expect(result.language.confidence == nil)
        #expect(result.language.sources == [edition, other])
        #expect(result.setCode.sources == [edition])
    }

    @Test func laterAgreementCannotEraseAConflictingOrRepairedReading() {
        let title = OCRLine(.title, "Lantern Watch", confidence: 0.98)
        let otherTitle = OCRLine(.title, "Lantern Witch", confidence: 0.78)
        let number = OCRLine(.footer, "R 0042", confidence: 0.99)
        let repaired = OCRLine(.footer, "R 0O42", confidence: 0.90)
        let edition = OCRLine(.footer, "TST • EN", confidence: 0.98)
        let otherLanguage = OCRLine(.footer, "FR", confidence: 0.87)
        let evidence = CardTextParser.parse([
            title, otherTitle, title, repaired, number, edition, otherLanguage, edition
        ])
        #expect(evidence.title.state == .conflict)
        #expect(evidence.title.value == nil)
        #expect(evidence.title.sources == [title, otherTitle, title])
        #expect(evidence.collectorNumber.value == "42")
        #expect(evidence.collectorNumber.confidence == 0.90)
        #expect(evidence.collectorNumber.needsReview)
        #expect(evidence.collectorNumber.sources == [repaired, number])
        #expect(evidence.language.state == .conflict)
        #expect(evidence.language.sources == [edition, otherLanguage, edition])
        #expect(evidence.language.confidence == nil)
    }
}
