import Foundation
import Testing
@testable import Bowerkeep

private actor ResolutionCatalog: PrintingCatalog {
    enum Call: Equatable {
        case exact(String, String)
        case fuzzy(String)
        case all(UUID)
    }

    private(set) var calls: [Call] = []
    private let exactResult: CatalogResult
    private let fuzzyResult: CatalogResult
    private let editions: [CardPrinting]
    private let failure: CatalogError?

    init(
        exact: [CardPrinting] = [], fuzzy: [CardPrinting] = [], editions: [CardPrinting] = [],
        stale: Bool = false, warning: CatalogError? = nil, failure: CatalogError? = nil
    ) {
        exactResult = CatalogResult(printings: exact, isStale: stale, warning: warning)
        fuzzyResult = CatalogResult(printings: fuzzy, isStale: false)
        self.editions = editions
        self.failure = failure
    }

    func exact(setCode: String, collectorNumber: String) throws -> CatalogResult {
        calls.append(.exact(setCode, collectorNumber))
        if let failure { throw failure }
        return exactResult
    }

    func fuzzy(name: String) -> CatalogResult {
        calls.append(.fuzzy(name))
        return fuzzyResult
    }

    func allPrintings(of printing: CardPrinting) -> CatalogResult {
        calls.append(.all(printing.id))
        return CatalogResult(printings: editions, isStale: false)
    }

    func batch(ids: [UUID]) -> CatalogResult {
        Issue.record("Recognition should not request a price refresh")
        return CatalogResult(printings: [], isStale: false)
    }
}

struct PrintingResolverTests {
    private func card(
        id: UUID = UUID(), oracleID: UUID? = nil,
        name: String = "Mist's Gate", code: String = "TST", number: String = "42a",
        language: String = "en", year: Int? = 2002, frame: String? = "1997",
        finishes: Set<CardFinish> = [.nonfoil], faces: [String] = []
    ) -> CardPrinting {
        CardPrinting(
            id: id, oracleID: oracleID, name: name, setCode: code, setName: "Test Edition",
            collectorNumber: number, language: language, typeLine: "Land", finishes: finishes, imageURL: nil,
            releaseYear: year, frame: frame, faceNames: faces
        )
    }

    private func lines(confidence: Double = 0.85) -> [OCRLine] {
        [
            OCRLine(.title, "  Mist’s   Gate ", confidence: confidence),
            OCRLine(.footer, "R 0042a", confidence: confidence),
            OCRLine(.footer, "TST •", confidence: confidence),
            OCRLine(.footer, "EN", confidence: confidence),
            OCRLine(.footer, "© 2002", confidence: confidence)
        ]
    }

    @Test(arguments: [0.85, 0.8500001, 1])
    func agreementAtOrAboveTheBoundaryStopsAfterExactLookup(_ confidence: Double) async throws {
        let exact = card(name: "MIST'S GATE", number: "42A")
        let catalog = ResolutionCatalog(exact: [exact])
        let resolver = PrintingResolver(catalog: catalog)
        let evidence = CardTextParser.parse(lines(confidence: confidence))
        let result = try await resolver.recognize(evidence)
        #expect(PrintingResolver.confidenceGate == 0.85)
        #expect(result == .ready(exact, .nonfoil))
        let calls = await catalog.calls
        #expect(calls == [.exact("TST", "42a")])
    }

    @Test(arguments: 0..<5)
    func noStrongFieldCanMakeUpForOneBelowTheGate(_ index: Int) async throws {
        var observations = lines(confidence: 1)
        let old = observations[index]
        observations[index] = OCRLine(old.region, old.text, confidence: 0.85.nextDown)
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [card()]))
        let result = try await resolver.recognize(CardTextParser.parse(observations))
        let review = try #require(result.reviewDetails)
        #expect(review.reason == .lowConfidence)
        #expect(review.candidates.count == 1)
    }

    @Test(arguments: 0..<3)
    func aMissingRequiredFieldAlwaysNeedsReview(_ index: Int) async throws {
        var readings = lines()
        readings.remove(at: index)
        let printing = card()
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [printing], fuzzy: [printing]))
        let decision = try await resolver.recognize(CardTextParser.parse(readings))
        let review = try #require(decision.reviewDetails)
        #expect(review.reason == .missingEvidence)
        #expect(review.candidates.map(\.id) == [printing.id])
    }

    @Test func optionalYearAndLanguageMayBeAbsentButCannotContradict() async throws {
        let printing = card()
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [printing]))
        let required = Array(lines().prefix(3))
        let exact = try await resolver.recognize(CardTextParser.parse(required))
        #expect(exact == .ready(printing, .nonfoil))
        for extra in ["FR", "© 1998", "ALT • EN", "R 0042b", "R 0O42a"] {
            let evidence = CardTextParser.parse(required + [OCRLine(.footer, extra, confidence: 1)])
            let result = try await resolver.recognize(evidence)
            #expect(result.reviewDetails != nil, "\(extra) must stay in review")
        }
        let conflicting = CardTextParser.parse(required + [OCRLine(.title, "Wind Hill", confidence: 1)])
        let conflict = try await resolver.recognize(conflicting)
        #expect(conflict.reviewDetails?.reason == .conflictingEvidence)
    }

    @Test func aRepairedCollectorCannotUnlockTheExactOrFinishGate() async throws {
        var observations = lines()
        observations[1] = OCRLine(.footer, "R 0O42a", confidence: 1)
        let evidence = CardTextParser.parse(observations)
        #expect(evidence.collectorNumber.value == "42a")
        #expect(evidence.collectorNumber.needsReview)
        let printing = card(finishes: [.foil, .etched])
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [printing]))
        let result = try await resolver.recognize(evidence)
        #expect(result.reviewDetails?.reason == .conflictingEvidence)
    }

    @Test func aResponseMustAgreeWithEveryIdentifierBeforeChoosingAnyFinish() async throws {
        let observations = CardTextParser.parse(lines())
        for wrong in [
            card(name: "Mists Gate"), card(name: "Mist's Gate!"), card(number: "42"),
            card(number: "42b"), card(code: "NOT"), card(year: 2001), card(year: nil),
            card(language: "fr"), card(finishes: [])
        ] {
            let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [wrong]))
            let decision = try await resolver.recognize(observations)
            let review = try #require(decision.reviewDetails)
            #expect(review.candidates.allSatisfy { $0.printing.language == "en" && !$0.printing.finishes.isEmpty })
        }
    }

    @Test func repeatedOrCompetingExactIdentitiesNeverSelectTheFirstPrinting() async throws {
        let first = card()
        let second = card(finishes: [.etched])
        for results in [[first, second], [second, first], [first, first]] {
            let catalog = ResolutionCatalog(exact: results, fuzzy: [first])
            let decision = try await PrintingResolver(catalog: catalog).recognize(CardTextParser.parse(lines()))
            let review = try #require(decision.reviewDetails)
            #expect(review.reason == .ambiguous)
            #expect(Set(review.candidates.map(\.id)) == Set(results.map(\.id)))
            #expect(review.candidates.count == Set(results.map(\.id)).count)
        }
    }

    @Test func staleOrWarnedExactResultsAndNetworkErrorsCannotAutoAdd() async throws {
        let printing = card()
        for catalog in [
            ResolutionCatalog(exact: [printing], stale: true),
            ResolutionCatalog(exact: [printing], warning: .malformed),
            ResolutionCatalog(fuzzy: [printing], failure: .unavailable)
        ] {
            let decision = try await PrintingResolver(catalog: catalog).recognize(CardTextParser.parse(lines()))
            let review = try #require(decision.reviewDetails)
            #expect(review.candidates.map(\.id) == [printing.id])
            #expect(review.isStale || review.warning != nil)
        }
    }

    @Test func fuzzyFallbackCannotBecomeExactAndKeepsBothSourcesOnDisagreement() async throws {
        let wrong = card(name: "Another Gate")
        let named = card(code: "AAA")
        let catalog = ResolutionCatalog(exact: [wrong], fuzzy: [named])
        let decision = try await PrintingResolver(catalog: catalog).recognize(CardTextParser.parse(lines()))
        let review = try #require(decision.reviewDetails)
        #expect(review.reason == .conflictingEvidence)
        #expect(Set(review.candidates.map(\.id)) == [wrong.id, named.id])
        let calls = await catalog.calls
        #expect(calls == [.exact("TST", "42a"), .fuzzy("Mist's Gate")])

        let lone = card()
        let fallback = PrintingResolver(catalog: ResolutionCatalog(fuzzy: [lone]))
        let result = try await fallback.recognize(CardTextParser.parse(lines()))
        #expect(result.reviewDetails?.candidates.map(\.id) == [lone.id])
    }

    @Test func blankObservationsNeverStartALookup() async throws {
        let catalog = ResolutionCatalog()
        let decision = try await PrintingResolver(catalog: catalog).recognize(CardTextParser.parse([]))
        let review = try #require(decision.reviewDetails)
        #expect(review.reason == .missingEvidence)
        #expect(review.candidates.isEmpty)
        let calls = await catalog.calls
        #expect(calls.isEmpty)
    }

    @Test func everySupportedFinishMustRemainAvailableAfterExactOrManualSelection() async throws {
        for choices: [CardFinish] in [
            [.foil], [.etched], [.nonfoil], [.nonfoil, .foil], [.foil, .etched],
            [.nonfoil, .etched], [.nonfoil, .foil, .etched]
        ] {
            let printing = card(finishes: Set(choices))
            let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [printing]))
            let result = try await resolver.recognize(CardTextParser.parse(lines()))
            let manual = PrintingDecision.confirmed(printing)
            #expect(result == manual)
            if choices.count == 1 {
                #expect(result == .ready(printing, choices[0]))
            } else {
                #expect(result == .chooseFinish(printing, choices))
            }
        }
        #expect(PrintingDecision.confirmed(card(finishes: [])).reviewDetails != nil)
        #expect(PrintingDecision.confirmed(card(language: "fr")).reviewDetails != nil)
    }

    @Test func doubleFacedCardsRequireAgreementOnTheSameSide() async throws {
        let printing = card(name: "Mist's Gate // Frost Road", faces: ["Mist's Gate", "Frost Road"])
        let catalog = ResolutionCatalog(exact: [printing], fuzzy: [printing])
        let resolver = PrintingResolver(catalog: catalog)
        let front = lines()
        let back = front.map {
            OCRLine($0.region, $0.region == .title ? "Frost Road" : $0.text, confidence: 0.95, face: .back)
        }
        for face in [OCRLine.Face.front, .back] {
            let result = try await resolver.recognize(CardTextParser.parse(front + back, face: face))
            #expect(result == .ready(printing, .nonfoil))
        }
        let mixed = [front[0]] + back.dropFirst()
        let incomplete = try await resolver.recognize(CardTextParser.parse(Array(mixed)))
        #expect(incomplete.reviewDetails != nil)
        let backwards = [OCRLine(.title, "Frost Road", confidence: 1)] + front.dropFirst()
        let wrongSide = try await resolver.recognize(CardTextParser.parse(Array(backwards)))
        #expect(wrongSide.reviewDetails != nil)
    }

    @Test func oldFrameRankingIsStableExplainedAndNeverAnAutomaticChoice() async throws {
        let evidence = CardTextParser.parse([
            OCRLine(.title, "Mist's Gate", confidence: 1),
            OCRLine(.footer, "042a/210 © 2002", confidence: 0.95)
        ])
        let best = card(code: "ZED")
        let otherFrame = card(code: "DEF", frame: "2015")
        let otherYear = card(code: "ABC", year: 2001)
        let otherNumber = card(code: "AAA", number: "19")
        let foreign = card(language: "de")
        let all = [otherYear, otherNumber, foreign, best, otherFrame]
        for order in [all, Array(all.reversed())] {
            let catalog = ResolutionCatalog(fuzzy: order)
            let decision = try await PrintingResolver(catalog: catalog).recognize(evidence)
            let review = try #require(decision.reviewDetails)
            #expect(review.candidates.map(\.id) == [best.id, otherFrame.id, otherYear.id, otherNumber.id])
            #expect(review.candidates.first?.matches == [.title, .collectorNumber, .year, .frame, .english])
            #expect(review.candidates.last?.matches.contains(.collectorNumber) == false)
            let calls = await catalog.calls
            #expect(calls == [.fuzzy("Mist's Gate")])
        }
    }

    @Test func tieBreaksAreDeterministicAndViewAllIsAlwaysAnExplicitChoice() async throws {
        let first = card(code: "AAA")
        let second = card(code: "AAA")
        let last = card(code: "ZZZ")
        let seed = card(code: "BBB")
        let tied = [first, second].sorted { $0.id.uuidString < $1.id.uuidString }
        let expected = (tied + [seed, last]).map(\.id)
        for editions in [[seed, last, second, first], [first, seed, second, last]] {
            let catalog = ResolutionCatalog(editions: editions)
            let resolver = PrintingResolver(catalog: catalog)
            let empty = CardTextParser.parse([])
            let result = try await resolver.viewAllPrintings(of: seed, for: empty)
            let review = try #require(result.reviewDetails)
            #expect(review.reason == .manual)
            #expect(review.candidates.map(\.id) == expected)
            let calls = await catalog.calls
            #expect(calls == [.all(seed.id)])
        }
        let one = PrintingResolver(catalog: ResolutionCatalog(editions: [card()]))
        let result = try await one.viewAllPrintings(of: seed, for: CardTextParser.parse(lines()))
        #expect(result.reviewDetails != nil)
    }

    @Test(arguments: ["a", "★", "†", "2", "04", "2/269"])
    func aSplitCollectorAcrossObservationsCannotSilentlySelectTheBase(_ fragment: String) async throws {
        let base = card(number: "42")
        let observations = [
            OCRLine(.title, base.name, confidence: 0.96),
            OCRLine(.footer, "R 0042", confidence: 0.95),
            OCRLine(.footer, fragment, confidence: 0.95),
            OCRLine(.footer, "TST • EN", confidence: 0.98)
        ]
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base], fuzzy: [base]))
        let result = try await resolver.recognize(CardTextParser.parse(observations))
        #expect(result.reviewDetails?.reason == .conflictingEvidence)
        #expect(result.reviewDetails?.candidates.map(\.id) == [base.id])
    }

    @Test func theOtherFaceAndAnArtistCreditCannotInvalidateACompleteCollector() async throws {
        let base = card(number: "42")
        let observations = [
            OCRLine(.title, base.name, confidence: 0.96),
            OCRLine(.footer, "R 0042", confidence: 0.95),
            OCRLine(.footer, "a", confidence: 0.95, face: .back),
            OCRLine(.footer, "TST • EN", confidence: 0.98),
            OCRLine(.footer, "Illus. Example Artist", confidence: 0.78)
        ]
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base]))
        let result = try await resolver.recognize(CardTextParser.parse(observations))
        #expect(result == .ready(base, .nonfoil))
    }

    @Test(arguments: [
        "a/269", "s•EN", "★ EN", "★EN", "★en Sample Artist", "a TST • EN", "2 TST • EN", "- 2", "†/269 R"
    ])
    func aDetachedCollectorPartCanShareAnObservationWithOtherFooterText(_ tail: String) async throws {
        let base = card(number: "42")
        let name = OCRLine(.title, base.name, confidence: 1)
        let number = OCRLine(.footer, "U 0042", confidence: 0.99)
        let fragment = OCRLine(.footer, tail, confidence: 0.89)
        let edition = OCRLine(.footer, "TST • EN", confidence: 0.98)
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base]))
        for lines in [[name, number, fragment, edition], [name, fragment, edition, number]] {
            let input = CardTextParser.parse(lines)
            #expect(input.collectorNumber.needsReview)
            #expect(input.collectorNumber.sources.contains(number))
            #expect(input.collectorNumber.sources.contains(fragment))
            #expect(input.collectorNumber.confidence == fragment.confidence)
            let decision = try await resolver.recognize(input)
            #expect(decision.reviewDetails?.reason == .conflictingEvidence)
            #expect(decision.reviewDetails?.candidates.map(\.id) == [base.id])
        }
    }

    @Test(arguments: ["TST • EN 004", "TST★EN 00 ", "TST • EN\n004"])
    func aSplitNumeratorAfterTheSetCannotSelectTheTrailingDigit(_ footer: String) async throws {
        let base = card(number: "2")
        let name = OCRLine(.title, base.name, confidence: 1)
        let number = OCRLine(.footer, "2/269 R", confidence: 0.99)
        let prefix = OCRLine(.footer, footer, confidence: 0.95)
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base]))
        for lines in [[name, number, prefix], [name, prefix, number]] {
            let input = CardTextParser.parse(lines)
            #expect(input.setCode.value == "TST")
            #expect(input.collectorNumber.value == "2")
            #expect(input.collectorNumber.needsReview)
            #expect(input.collectorNumber.sources.contains(prefix))
            #expect(input.collectorNumber.confidence == prefix.confidence)
            let decision = try await resolver.recognize(input)
            #expect(decision.reviewDetails?.reason == .conflictingEvidence)
            #expect(decision.reviewDetails?.candidates.map(\.id) == [base.id])
        }
    }

    @Test(arguments: ["© 2002", "© 1993 – 2002 ", "(c) 2002"])
    func aCopyrightYearOnTheEditionLineIsNotADetachedCollectorPrefix(_ credit: String) async throws {
        let base = card(number: "2")
        let input = CardTextParser.parse([
            OCRLine(.title, base.name, confidence: 1),
            OCRLine(.footer, "TST • EN " + credit, confidence: 0.92),
            OCRLine(.footer, "2/269 R", confidence: 0.97)
        ])
        #expect(input.copyrightYear.value == 2002)
        #expect(!input.collectorNumber.needsReview)
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base]))
        let decision = try await resolver.recognize(input)
        #expect(decision == .ready(base, .nonfoil))
    }

    @Test(arguments: ["40K • EN", "40K★EN", "40K EN"])
    func aNumericSetCodeOnItsOwnLineDoesNotExtendTheCollector(_ edition: String) async throws {
        let base = card(code: "40K", number: "42")
        let input = CardTextParser.parse([
            OCRLine(.title, base.name, confidence: 0.96),
            OCRLine(.footer, "U 0042", confidence: 0.95),
            OCRLine(.footer, edition, confidence: 0.96),
            OCRLine(.footer, "© 2002", confidence: 0.90)
        ])
        let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [base]))
        let decision = try await resolver.recognize(input)
        #expect(decision == .ready(base, .nonfoil))
    }

    @Test func aContradictoryFaceListCannotOverrideTheCanonicalPrintingName() async throws {
        let inconsistent = [
            card(name: "Other Gate", faces: ["Mist's Gate"]),
            card(name: "Other Gate // Frost Road", faces: ["Mist's Gate", "Frost Road"]),
            card(name: "Mist's Gate // Frost Road", faces: ["Frost Road", "Mist's Gate"])
        ]
        for printing in inconsistent {
            let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: [printing]))
            let decision = try await resolver.recognize(CardTextParser.parse(lines()))
            #expect(decision.reviewDetails?.reason == .conflictingEvidence)
        }
    }

    @Test func conflictingMetadataForTheSameIdentifierCannotChangeWithResponseOrder() async throws {
        let original = card()
        let id = original.id
        let reliable = card(code: "OTH")
        let alternatives = [
            card(id: id, finishes: [.nonfoil, .foil]),
            card(id: id, year: 2001),
            card(id: id, frame: "2015"),
            card(id: id, faces: ["Unrelated", "Another"]),
            card(id: id, name: "Unrelated")
        ]
        for updated in alternatives {
            for order in [[original, updated], [updated, original]] {
                let catalog = ResolutionCatalog(exact: order, fuzzy: [reliable])
                let resolver = PrintingResolver(catalog: catalog)
                let decision = try await resolver.recognize(CardTextParser.parse(lines()))
                let review = try #require(decision.reviewDetails)
                #expect(review.reason == .ambiguous)
                #expect(!review.candidates.contains(where: { $0.id == id }))
            }
        }
    }

    @Test func aSingleIdentifierWithTwoOracleIdentitiesCannotBeManuallyConfirmed() async throws {
        let id = UUID()
        let a = card(id: id, oracleID: UUID())
        let b = card(id: id, oracleID: UUID())
        for order in [[a, b], [b, a]] {
            let resolver = PrintingResolver(catalog: ResolutionCatalog(exact: order))
            let decision = try await resolver.recognize(CardTextParser.parse(lines()))
            let review = try #require(decision.reviewDetails)
            #expect(review.reason == .ambiguous)
            #expect(review.candidates.isEmpty)
        }
    }
}
