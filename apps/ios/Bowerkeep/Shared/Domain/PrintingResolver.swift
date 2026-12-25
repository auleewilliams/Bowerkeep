import Foundation

protocol PrintingRecognizing: CardRecognizer where Input == CardEvidence, Resolution == PrintingDecision {
    func viewAllPrintings(of seed: CardPrinting, for evidence: CardEvidence) async throws -> PrintingDecision
}

/// Resolves one reading and never mutates inventory. Fuzzy and manual results stay in review.
struct PrintingResolver: PrintingRecognizing {
    static let confidenceGate = 0.85
    let catalog: any PrintingCatalog

    func recognize(_ input: CardEvidence) async throws -> PrintingDecision {
        try Task.checkCancellation()
        var exact = CatalogResult(printings: [], isStale: false)
        if let code = input.setCode.value, let number = input.collectorNumber.value {
            exact = try await lookup { try await catalog.exact(setCode: code, collectorNumber: number) }
        }

        let reason = input.reviewReason(for: exact)
        if reason == nil, let printing = exact.printings.first {
            return .confirmed(printing)
        }

        var sources = [exact]
        if let title = input.title.value, !title.isEmpty,
           !exact.printings.contains(where: { $0.agrees(with: title, on: input.face) }) {
            let named = try await lookup { try await catalog.fuzzy(name: title) }
            sources.append(named)
            // Individually cached printings can also be a partial set. Only
            // expand a named result if it points to one card identity.
            if exact.printings.isEmpty, named.warning == nil,
               let seed = named.printings.first, seed.isSelectable,
               named.printings.count == 1 || (seed.oracleID != nil &&
                   named.printings.allSatisfy({ $0.oracleID == seed.oracleID })),
               input.collectorNumber.value != nil || input.copyrightYear.value != nil {
                sources.append(try await lookup { try await catalog.allPrintings(of: seed) })
            }
        }
        return review(input, reason: reason ?? .noExactMatch, sources: sources)
    }

    func viewAllPrintings(of seed: CardPrinting, for evidence: CardEvidence) async throws -> PrintingDecision {
        let search = try await lookup { try await catalog.allPrintings(of: seed) }
        return review(evidence, reason: .manual, sources: [search])
    }

    private func lookup(_ request: () async throws -> CatalogResult) async throws -> CatalogResult {
        try Task.checkCancellation()
        do {
            let result = try await request()
            try Task.checkCancellation()
            return result
        } catch let error as CatalogError {
            try Task.checkCancellation()
            return CatalogResult(printings: [], isStale: false, warning: error)
        }
    }

    private func review(
        _ evidence: CardEvidence, reason: PrintingReview.Reason, sources: [CatalogResult]
    ) -> PrintingDecision {
        var candidates: [UUID: CardPrinting] = [:]
        var disputed: Set<UUID> = []
        // Compare snapshots before filtering. An unsupported or conflicting
        // second record must not make the first record safe to select.
        for printing in sources.flatMap(\.printings) {
            if let earlier = candidates[printing.id], earlier != printing {
                disputed.insert(printing.id)
            }
            candidates[printing.id] = printing
        }
        let ranked = candidates.values
            .filter { !disputed.contains($0.id) && $0.isSelectable }
            .map { PrintingCandidate($0, evidence: evidence) }
            .sorted { $0.precedes($1) }
        let warnings = sources.compactMap(\.warning)
        return .review(PrintingReview(
            reason: reason, candidates: ranked, isStale: sources.contains(where: \.isStale),
            warning: warnings.first(where: { $0 != .notFound }) ?? warnings.first
        ))
    }
}

extension CardEvidence {
    /// Evidence can rule out automatic filing even before a catalogue lookup.
    var evidenceIssue: PrintingReview.Reason? {
        let checks = [
            issue(title, in: .title), issue(setCode, in: .footer), issue(collectorNumber, in: .footer),
            issue(language, in: .footer, optional: true), issue(copyrightYear, in: .footer, optional: true)
        ]
        if checks.contains(.conflictingEvidence) { return .conflictingEvidence }
        if checks.contains(.missingEvidence) { return .missingEvidence }
        if checks.contains(.lowConfidence) { return .lowConfidence }
        return nil
    }

    struct Footer: Equatable, Sendable {
        let code: String
        let number: String
    }

    /// A weak observation may prevent a repeat. It cannot enable a capture or a save.
    var observedFooter: Footer? {
        guard let code = setCode.value, let number = collectorNumber.value else { return nil }
        return Footer(code: code.lowercased(), number: number.lowercased())
    }

    /// A clear footer can distinguish two printings with the same name even
    /// when the title was unreadable. It cannot authorize filing on its own.
    var reliableFooter: Footer? {
        guard issue(setCode, in: .footer) == nil, issue(collectorNumber, in: .footer) == nil else { return nil }
        return observedFooter
    }

    /// A nil result is possible only for one exact, supported, fresh printing.
    fileprivate func reviewReason(for exact: CatalogResult) -> PrintingReview.Reason? {
        if let evidenceIssue { return evidenceIssue }
        guard exact.printings.count <= 1 else { return .ambiguous }
        guard !exact.isStale, exact.warning == nil else {
            return exact.warning == .notFound ? .noExactMatch : .catalogue
        }
        guard let printing = exact.printings.first else { return .noExactMatch }
        guard let observedTitle = title.value,
              printing.agrees(with: observedTitle, on: face),
              printing.setCode.lowercased() == setCode.value?.lowercased(),
              printing.collectorNumber.lowercased() == collectorNumber.value?.lowercased(),
              language.value == nil || language.value == printing.language,
              copyrightYear.value == nil || copyrightYear.value == printing.releaseYear else {
            return .conflictingEvidence
        }
        return nil
    }

    private func issue<Value>(
        _ field: OCRField<Value>, in region: OCRLine.Region, optional: Bool = false
    ) -> PrintingReview.Reason? {
        if field.state == .missing { return optional ? nil : .missingEvidence }
        guard !field.needsReview, !field.sources.isEmpty,
              field.sources.allSatisfy({ $0.face == face && $0.region == region }) else {
            return .conflictingEvidence
        }
        guard field.sources.allSatisfy({ (PrintingResolver.confidenceGate...1).contains($0.confidence) }) else {
            return .lowConfidence
        }
        return nil
    }
}
