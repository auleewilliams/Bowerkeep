import SwiftUI

struct DeckStats: View {
    let deck: CommanderDeck
    @Environment(\.dynamicTypeSize) private var textSize

    private var stacked: Bool {
        textSize > .xLarge || deck.total.amount.count > 8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CollectionPanel {
                let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    stat("\(deck.cards.count)", deck.cards.count == 1 ? "physical card" : "physical cards",
                         label: deck.countLabel, id: "count", warn: deck.countWarning != nil)
                    Divider()
                    stat("\(deck.commanderCount)", deck.commanderCount == 1 ? "commander" : "commanders",
                         label: deck.commanderLabel, id: "commanders")
                    Divider()
                    let value = deck.total.cents == nil ? "unavailable" : deck.total.amount
                    stat(deck.total.amount, "indicative", label: "Indicative value \(value)", id: "value")
                }
            }
            if let oldest = deck.total.oldestQuote, let rate = deck.total.rate {
                DisclosureGroup("Price sources") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(deck.total.sources.joined(separator: ", ")) · USD")
                        Text("Oldest price \(oldest.formatted(date: .abbreviated, time: .shortened))")
                        Text("\(rate.source) · USD to AUD · \(rate.effectiveAt.formatted(.iso8601.year().month().day()))")
                        Text("Rate retrieved \(rate.retrievedAt.formatted(date: .abbreviated, time: .shortened))")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }
                .font(.caption)
                .foregroundStyle(Paper.muted)
                .frame(minHeight: 44)
            }
            if let note = deck.total.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Paper.muted)
            }
        }
    }

    private func stat(_ value: String, _ caption: String, label: String, id: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.monospaced().bold())
                .foregroundStyle(warn ? Paper.ochre : Paper.ink)
                .minimumScaleFactor(0.76)
                .accessibilityLabel(label)
                .accessibilityIdentifier("deck.\(id)")
            Text(caption)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Paper.muted)
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DeckCardHeading: View {
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Divider()
        HStack(spacing: 8) {
            Text("CARD").frame(maxWidth: .infinity, alignment: .leading)
            if textSize <= .xLarge {
                Text("SET · №").frame(width: 74, alignment: .leading)
                Text("COND").frame(width: 58, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .font(.caption2.monospaced().weight(.medium))
        .tracking(0.9)
        .foregroundStyle(Paper.muted)
        .accessibilityHidden(true)
        Divider()
    }
}

struct DeckCardRow: View {
    let card: DeckCard
    let loose: Bool
    let detail: String?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var printing: CardPrinting { card.printing }
    private var copy: OwnedCardCopy { card.copy }
    private var edition: String { "\(printing.setCode.uppercased()) · \(printing.collectorNumber)" }
    private var expanded: Bool { textSize > .xLarge || edition.count > 10 }
    private var role: String { copy.isCommander ? "Commander, " : "" }
    private var identity: String { "Copy \(copy.id.uuidString.prefix(8))" }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(printing.name)
                        .font(.system(.body, design: .serif, weight: .semibold))
                    if copy.isCommander {
                        Text("COMMANDER")
                            .font(.caption2.monospaced().weight(.semibold))
                            .tracking(1)
                            .foregroundStyle(Paper.forest)
                    }
                    if loose || copy.finish != .nonfoil || expanded || detail != nil {
                        Text(copy.finish.label)
                            .font(.caption)
                            .foregroundStyle(Paper.muted)
                    }
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Paper.muted)
                    }
                    if expanded {
                        Text("\(edition) · \(copy.condition.label)")
                            .font(.caption.monospaced())
                            .foregroundStyle(Paper.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !expanded {
                    Text(edition)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Paper.muted)
                        .frame(width: 74, alignment: .leading)
                    Text(copy.condition.shortLabel)
                        .font(.caption.monospaced().weight(.medium))
                        .frame(width: 58, alignment: .trailing)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(minHeight: 48)
            .background(copy.isCommander ? Paper.forest.opacity(0.07) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(role)\(printing.name), \(edition), \(copy.finish.label), \(copy.condition.label), \(detail ?? identity)")
        .accessibilityHint(loose ? "Review this copy before moving it" : "Edit commander status or return to Collection")
        .accessibilityIdentifier("deck.\(loose ? "loose" : "card").\(printing.setCode.uppercased()).\(printing.collectorNumber)")
    }
}
