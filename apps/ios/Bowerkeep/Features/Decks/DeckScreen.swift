import SwiftUI

struct DeckScreen: View {
    let model: DeckModel
    let scan: ScanSessionModel
    @State private var selected: UUID?
    @State private var action: DeckAction?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.needsReload {
                    ContentUnavailableView {
                        Label("Couldn’t load decks", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text("Reload to see the latest changes.")
                    } actions: {
                        Button("Reload decks") { Task { await model.reload() } }
                            .buttonStyle(CollectionButtonStyle())
                    }
                } else if !model.hasSnapshot {
                    ProgressView("Loading decks…").frame(maxWidth: .infinity, minHeight: 180)
                } else if let selected, let deck = model.deck(selected) {
                    detail(deck)
                } else {
                    list
                }
            }
            .disabled(model.busy)
            .padding(.bottom, 24)
        }
        .id(selected)
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .tint(Paper.forest)
        .task { await model.reload() }
        .sheet(item: $action) { item in
            DeckActionSheet(action: item, model: model, scan: scan) { destination in
                selected = destination
                action = nil
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    title("Decks").fixedSize()
                    Spacer(minLength: 10)
                    addDeck.fixedSize()
                }
                VStack(alignment: .leading) {
                    title("Decks")
                    addDeck
                }
            }
            if model.decks.isEmpty {
                CollectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No decks yet")
                            .font(.system(.title3, design: .serif, weight: .semibold))
                            .accessibilityIdentifier("deck.empty")
                        Text("Create a Commander deck to file scans here or move physical copies from Collection.")
                            .font(.subheadline)
                            .foregroundStyle(Paper.muted)
                    }
                    .padding(16)
                }
            } else {
                CollectionPanel(heading: "COMMANDER DECKS") {
                    ForEach(model.decks) { deck in
                        if deck.id != model.decks.first?.id { Divider() }
                        Button { selected = deck.id } label: {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(deck.label)
                                        .font(.system(.title3, design: .serif, weight: .semibold))
                                    Text("\(deck.countLabel) · \(deck.commanderLabel)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(deck.countWarning == nil ? Paper.muted : Paper.ochre)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Paper.forest)
                            }
                            .padding(15)
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(deck.label), \(deck.countLabel), \(deck.commanderLabel)")
                        .accessibilityIdentifier("deck.open.\(deck.label)")
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
    }

    private var addDeck: some View {
        Button { action = .create } label: {
            Label("New deck", systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 48)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("deck.new")
    }

    private func title(_ name: String) -> some View {
        Text(name)
            .font(.system(.title, design: .serif, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("deck.title")
    }

    @ViewBuilder
    private func detail(_ deck: CommanderDeck) -> some View {
        let navigation = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 14))
        VStack(alignment: .leading, spacing: 12) {
            navigation {
                Button { selected = nil } label: {
                    Label("Decks", systemImage: "chevron.left")
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Back to decks")
                .accessibilityIdentifier("deck.back")
                HStack(spacing: 14) {
                    Spacer(minLength: 0)
                    Button { action = .rename(deck.deck) } label: {
                        Text("Rename")
                            .frame(minWidth: 48, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("deck.rename")
                    Button { action = .delete(deck) } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 48, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Delete deck")
                    .accessibilityIdentifier("deck.delete")
                }
            }
            .font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 5) {
                title(deck.label)
                let created = deck.deck.sync.createdAt.formatted(.relative(presentation: .named))
                Text("COMMANDER DECK · CREATED \(created.uppercased())")
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(0.7)
                    .foregroundStyle(Paper.muted)
            }

            DeckStats(deck: deck)
            if let warning = deck.warning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark").font(.caption.bold()).accessibilityHidden(true)
                    Text(warning)
                        .font(.caption)
                        .accessibilityLabel("Deck warning. \(warning)")
                        .accessibilityIdentifier("deck.warning")
                }
                .foregroundStyle(Paper.ink.opacity(0.84))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Paper.ochre.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            Button { action = .allocate(deck) } label: {
                Label("Move from Collection", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(CollectionButtonStyle(prominent: false))
            .accessibilityIdentifier("deck.allocate")
            if deck.cards.isEmpty {
                Text("To scan directly into this deck, choose it in Scan before filing the first card.")
                    .font(.subheadline)
                    .foregroundStyle(Paper.muted)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
        if !deck.cards.isEmpty {
            DeckCardHeading()
            LazyVStack(spacing: 0) {
                ForEach(deck.cards) { card in
                    DeckCardRow(card: card, loose: false, detail: model.disambiguation(for: card)) {
                        action = .copy(deck, card)
                    }
                    Divider()
                }
            }
        }
    }
}
