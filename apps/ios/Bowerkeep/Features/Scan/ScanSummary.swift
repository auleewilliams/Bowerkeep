import SwiftUI

struct ScanSummary: View {
    let session: ScanSessionModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmLeaving = false

    private var minutes: Int {
        max(0, Int((session.endedAt ?? session.startedAt).timeIntervalSince(session.startedAt) / 60))
    }

    var body: some View {
        let valuable = session.highValue
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    heading
                    adaptiveRow {
                        statistic(
                            number: session.unresolvedCount, caption: "Unresolved · Review",
                            label: "\(session.unresolvedCount) unresolved", id: "summary.unresolved"
                        )
                        statistic(
                            number: valuable.count,
                            caption: "New at \(CollectionText.thresholdLabel(session.threshold))+",
                            label: highValueLabel(valuable.count), id: "summary.valuable", color: Paper.ochre
                        )
                    }
                    ForEach(session.failedUndos) { item in
                        Text("Undo failed for \(item.printing.name) · \(item.printing.printingLabel) · \(item.copy.finish.label). Check the copy in Collection.")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Paper.ochre)
                    }
                    if !valuable.isEmpty {
                        highValue(valuable)
                    }
                    Text("Indicative retail values use Scryfall USD prices and the daily ECB rate. A buyer’s offer may differ. Copies without an AUD value are left out of the high-value total.")
                        .font(.footnote)
                        .foregroundStyle(Paper.muted)
                    if session.unresolvedCount > 0 {
                        Text("Review these cards before starting another session. Unresolved cards haven’t been added.")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Paper.forest)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 22)
            }
            actions
        }
        .foregroundStyle(Paper.ink)
        .background(Paper.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .confirmationDialog("Leave the unresolved cards?", isPresented: $confirmLeaving, titleVisibility: .visible) {
            Button("Leave unresolved and scan again", role: .destructive) { session.scanAgain() }
            Button("Keep reviewing", role: .cancel) {}
        } message: {
            Text("This ends review for this session. You can scan those cards again. Your filed copies stay saved.")
        }
    }

    private func highValueLabel(_ count: Int) -> String {
        let noun = count == 1 ? "card" : "cards"
        return "\(count) new high-value \(noun) at \(CollectionText.thresholdLabel(session.threshold)) or more"
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SESSION ENDED · \(minutes) MIN")
                .font(.caption2.monospaced().weight(.medium))
                .tracking(1)
                .foregroundStyle(Paper.muted)
            Text(session.countLabel)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("summary.count")
            Text(session.destinationLabel)
                .font(.subheadline)
                .foregroundStyle(Paper.muted)
                .accessibilityIdentifier("summary.destination")
        }
    }

    private func statistic(number: Int, caption: String, label: String, id: String, color: Color = Paper.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(number)").font(.title.monospaced().bold()).foregroundStyle(color)
                .accessibilityLabel(label)
                .accessibilityIdentifier(id)
            Text(caption).font(.caption.weight(.medium)).foregroundStyle(Paper.muted)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
    }

    private func highValue(_ items: [FiledScan]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("NEW HIGH VALUE")
                .font(.caption2.monospaced().weight(.medium))
                .tracking(1)
                .foregroundStyle(Paper.muted)
                .accessibilityAddTraits(.isHeader)
                .padding(14)
            ForEach(items) { item in
                Divider()
                let card = item.printing
                let finish = item.copy.finish
                let value = session.value(for: card, finish: finish)
                VStack(alignment: .leading, spacing: 5) {
                    adaptiveRow {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.name).font(.system(.body, design: .serif, weight: .semibold))
                            Text("\(card.setCode.uppercased()) · \(card.collectorNumber) · \(finish.label)")
                                .font(.caption.monospaced())
                                .foregroundStyle(Paper.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(value?.amountLabel ?? "No price")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(Paper.ochre)
                            .accessibilityIdentifier("summary.highValue.\(card.setCode.uppercased()).\(card.collectorNumber).\(finish.rawValue)")
                    }
                    Text(value?.sourceLabel ?? "Indicative value unavailable")
                        .font(.caption2)
                        .foregroundStyle(Paper.muted)
                }
                .padding(14)
                .accessibilityElement(children: .contain)
            }
        }
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
    }

    private var adaptiveRow: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var actions: some View {
        adaptiveRow {
            Button("Review \(session.unresolvedCount)") { session.reviewNext() }
                .buttonStyle(ScanAction(prominent: false))
                .disabled(session.unresolvedCount == 0)
                .opacity(session.unresolvedCount == 0 ? 0.55 : 1)
                .accessibilityIdentifier("summary.review")
            Button("Scan again") {
                if session.unresolvedCount == 0 { session.scanAgain() } else { confirmLeaving = true }
            }
            .buttonStyle(ScanAction())
            .accessibilityIdentifier("summary.again")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}
