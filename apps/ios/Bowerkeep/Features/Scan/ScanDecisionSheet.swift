import SwiftUI

struct ScanDecisionSheet: View {
    let session: ScanSessionModel
    let actions: ScanSessionModel.DecisionActions
    let artwork: any ArtworkProviding
    let search: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let item = session.unsaved {
                        ScanHeading(
                            label: "NOT FILED", title: item.printing.name,
                            detail: "\(item.printing.printingLabel) · \(item.finish.label)",
                            accent: Paper.ochre
                        )
                        Button("Try saving again") { Task { await actions.retrySave() } }
                            .buttonStyle(ScanAction())
                            .accessibilityIdentifier("scan.retrySave")
                    } else if let card = session.finishPrinting {
                        finishOptions(card)
                    } else if let review = session.review {
                        printingOptions(review)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 10)
            }
            if let message = session.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Paper.ochre)
                    .padding(.horizontal, 20)
            }
            HStack(spacing: 14) {
                if session.message != nil && !session.showingSummary {
                    Button("Discard", role: .destructive) { Task { await actions.discardChoice() } }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("scan.discard")
                }
                Button(session.showingSummary ? "Keep unresolved" : "Review later") {
                    Task { await actions.deferChoice() }
                }
                .buttonStyle(ScanAction(prominent: false))
                .accessibilityIdentifier("scan.later")
                if session.busy { ProgressView().tint(Paper.forest) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .disabled(session.busy)
        .foregroundStyle(Paper.ink)
        .background(Paper.background.ignoresSafeArea())
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.79), .large])
    }

    @ViewBuilder private func finishOptions(_ card: CardPrinting) -> some View {
        ScanHeading(
            label: "FINISH REQUIRED", title: card.name,
            detail: "\(card.setName) · \(card.collectorNumber) · Choose the finish on your copy."
        )
        VStack(spacing: 8) {
            ForEach(session.finishes, id: \.self) { finish in
                let quote = session.finishQuote(finish)
                let amount = quote?.amount ?? "No price"
                Button {
                    Task { await actions.chooseFinish(finish) }
                } label: {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 12))
                    VStack(alignment: .leading, spacing: 6) {
                        layout {
                            Text(finish.label)
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(amount)
                                .font(.subheadline.monospaced().weight(.semibold))
                                .foregroundStyle(quote?.highValue == true ? Paper.ochre : Paper.muted)
                        }
                        if let source = quote?.source {
                            Text(source)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Paper.muted)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
                .buttonStyle(DecisionStyle())
                .accessibilityLabel("\(finish.label), \(amount)")
                .accessibilityValue(quote?.source ?? "")
                .accessibilityIdentifier("scan.finish.\(finish.rawValue)")
                .accessibilityHint("File one physical copy")
            }
        }
        Text("Indicative retail values only. Check the finish on the card before choosing.")
            .font(.footnote)
            .foregroundStyle(Paper.muted)
    }

    @ViewBuilder private func printingOptions(_ review: PrintingReview) -> some View {
        ScanHeading(
            label: review.reason == .manual ? "ALL PRINTINGS" : "REVIEW · NO EXACT PRINTING",
            title: session.evidence?.title.value ?? "Check the printing",
            detail: explanation(review.reason), accent: Paper.ochre
        )
        if let evidence = session.evidence {
            HStack {
                if let confidence = evidence.title.confidence {
                    Text("Title \(confidence.formatted(.percent))")
                }
                Text([evidence.setCode.value, evidence.collectorNumber.value, evidence.language.value?.uppercased()]
                    .map { $0 ?? "—" }.joined(separator: " · "))
            }
            .font(.caption.monospaced())
            .foregroundStyle(Paper.muted)
        }
        if review.isStale || (review.warning != nil && review.warning != .notFound) {
            Label("Some printings may be missing or out of date.", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(Paper.ochre)
        }
        let variants = Dictionary(grouping: review.candidates.map(\.printing), by: \.printingLabel)
        LazyVStack(spacing: 8) {
            ForEach(review.candidates) { candidate in
                let card = candidate.printing
                let detail = card.variantDescription(in: variants[card.printingLabel] ?? [])
                let identifier = card.choiceIdentifier(disambiguate: detail != nil)
                Button {
                    Task { await actions.choosePrinting(card.id) }
                } label: {
                    HStack(spacing: 12) {
                        CandidateThumbnail(card: card, artwork: artwork)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.name)
                                .font(.system(.body, design: .serif, weight: .semibold))
                            Text("\(card.setName) · \(card.setCode.uppercased()) \(card.collectorNumber)")
                                .font(.subheadline.weight(.medium))
                            Text(metadata(card, detail: detail))
                                .font(.caption.monospaced())
                                .foregroundStyle(Paper.muted)
                            if !candidate.matches.isEmpty {
                                Text("Matches " + candidate.matches.map(clue).joined(separator: ", "))
                                    .font(.caption).foregroundStyle(Paper.forest)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Paper.muted)
                            .accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading)
                }
                .buttonStyle(DecisionStyle())
                .accessibilityIdentifier("scan.candidate.\(identifier)")
                .accessibilityHint(card.finishes.count == 1 ? "File one physical copy" : "Choose a finish")
            }
        }
        if review.reason != .manual, let seed = review.candidates.first {
            Button("View all printings of \(seed.printing.name)") {
                Task { await actions.viewAllPrintings(of: seed.id) }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Paper.forest)
            .accessibilityIdentifier("scan.viewAll")
        }
        Button(action: search) {
            Label("Search manually", systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Paper.forest)
        .accessibilityIdentifier("scan.search")
    }

    private func metadata(_ printing: CardPrinting, detail: String?) -> String {
        if let detail { return "\(printing.language.uppercased()) · \(detail)" }
        let year = printing.releaseYear.map { String($0) } ?? "Year unknown"
        let frame = printing.frame.map { "Frame \($0)" } ?? "Frame unknown"
        return "\(year) · \(frame) · \(printing.language.uppercased())"
    }

    private func clue(_ match: PrintingCandidate.Match) -> String {
        switch match {
        case .title: "title"
        case .setCode: "set"
        case .collectorNumber: "number"
        case .year: "year"
        case .frame: "frame"
        case .english: "English"
        }
    }

    private func explanation(_ reason: PrintingReview.Reason) -> String {
        switch reason {
        case .missingEvidence: "Part of the card was unreadable. Check the set, collector number, year and frame."
        case .conflictingEvidence: "The details disagree. Check the printing against your card."
        case .lowConfidence: "A reading is uncertain. Check the name and footer."
        case .ambiguous: "More than one printing fits. Compare the number, year and frame."
        case .noExactMatch: "No exact match. Check the name and footer or search manually."
        case .catalogue: "Couldn’t verify the printing. Check your connection or search manually."
        case .manual: "Choose the exact printing on the card."
        }
    }
}

private struct DecisionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: 24)
            .padding(13)
            .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(configuration.isPressed ? Paper.forest : Paper.rule)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}

private struct CandidateThumbnail: View {
    let card: CardPrinting
    let artwork: any ArtworkProviding
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4).fill(Paper.forest.opacity(0.1))
                Image(systemName: "rectangle.stack").foregroundStyle(Paper.forest)
            }
        }
        .frame(width: 40, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: card) {
            image = nil
            guard let data = await artwork.artwork(for: card), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}
