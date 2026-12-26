import SwiftUI

enum DeckAction: Identifiable {
    case create
    case rename(Deck)
    case delete(CommanderDeck)
    case allocate(CommanderDeck)
    case copy(CommanderDeck, DeckCard)

    var id: String {
        switch self {
        case .create: "create"
        case let .rename(deck): "rename.\(deck.id)"
        case let .delete(deck): "delete.\(deck.id)"
        case let .allocate(deck): "allocate.\(deck.id)"
        case let .copy(_, card): "copy.\(card.id)"
        }
    }
}

struct DeckActionSheet: View {
    let action: DeckAction
    let model: DeckModel
    let scan: ScanSessionModel
    let complete: (UUID?) -> Void
    @State private var name: String
    @State private var selected: DeckCard?
    @State private var saving = false
    @State private var error: String?

    init(action: DeckAction, model: DeckModel, scan: ScanSessionModel, complete: @escaping (UUID?) -> Void) {
        self.action = action
        self.model = model
        self.scan = scan
        self.complete = complete
        if case let .rename(deck) = action {
            _name = State(initialValue: deck.name)
        } else {
            _name = State(initialValue: "")
        }
    }

    var body: some View {
        Group {
            switch action {
            case .create: nameForm(nil)
            case let .rename(deck): nameForm(deck)
            case let .delete(deck): deletion(deck)
            case let .copy(deck, card): copyForm(card, in: deck, movingIn: false)
            case let .allocate(deck):
                if let selected {
                    copyForm(selected, in: deck, movingIn: true)
                } else {
                    AvailableCards(model: model, label: deck.label) { selected = $0 }
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .alert("Couldn’t save this change", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func nameForm(_ deck: Deck?) -> some View {
        CollectionSheet(eyebrow: "COMMANDER DECK", title: deck == nil ? "New deck" : "Rename deck") {
            TextField("Deck name", text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .padding(14)
                .background(Paper.raised, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Paper.rule).allowsHitTesting(false) }
                .accessibilityLabel("Deck name")
                .accessibilityIdentifier("deck.name")
            Button(deck == nil ? "Create deck" : "Save name") {
                submit {
                    if let deck { return try await model.rename(deck, to: name).id }
                    return try await model.create(name).id
                }
            }
            .buttonStyle(CollectionButtonStyle())
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("deck.save")
        }
    }

    private func deletion(_ deck: CommanderDeck) -> some View {
        CollectionSheet(eyebrow: "DELETE DECK", title: deck.label) {
            Text("Every physical copy in this deck will return to Collection. Commander flags will be cleared. You can’t undo this change.")
                .font(.subheadline)
            if scan.destination == .deck(deck.id) {
                Text("This will finish the current scan into this deck. Your next session will start in Collection.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Paper.forest)
            }
            Button("Delete deck", role: .destructive) {
                submit {
                    try await model.delete(deck.deck, scan: scan)
                    return nil
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("deck.confirmDelete")
        }
    }

    private func copyForm(_ card: DeckCard, in deck: CommanderDeck, movingIn: Bool) -> some View {
        CollectionSheet(eyebrow: movingIn ? "MOVE FROM COLLECTION" : "PHYSICAL COPY", title: card.printing.name) {
            CollectionPanel {
                VStack(alignment: .leading, spacing: 7) {
                    Text(card.printing.setName)
                        .font(.subheadline.weight(.semibold))
                    Text(card.printing.printingLabel)
                        .font(.caption.monospaced())
                    Text(card.printing.confirmedEdition)
                        .font(.caption)
                        .foregroundStyle(Paper.muted)
                    Divider()
                    Text("\(card.copy.finish.label) · \(card.copy.condition.label)")
                        .font(.subheadline)
                    Text("Copy \(card.id.uuidString.prefix(8))")
                        .font(.caption.monospaced())
                        .foregroundStyle(Paper.muted)
                }
                .padding(14)
            }
            Text(movingIn ? "Move this copy to \(deck.label)?" : "In \(deck.label)")
                .font(.subheadline.weight(.medium))
            if movingIn {
                Button("Move this copy") {
                    submit {
                        try await model.move(card, to: .deck(deck.id))
                        return deck.id
                    }
                }
                .buttonStyle(CollectionButtonStyle())
                .accessibilityIdentifier("deck.confirmMove")
                Button("Choose a different copy") { selected = nil }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button(card.copy.isCommander ? "Unmark commander" : "Mark as commander") {
                    submit {
                        try await model.markCommander(card, enabled: !card.copy.isCommander)
                        return deck.id
                    }
                }
                .buttonStyle(CollectionButtonStyle())
                .accessibilityIdentifier("deck.commander")
                Button("Move to Collection") {
                    submit {
                        try await model.move(card, to: .collection)
                        return deck.id
                    }
                }
                .buttonStyle(CollectionButtonStyle(prominent: false))
                .accessibilityIdentifier("deck.return")
            }
        }
    }

    private func submit(_ operation: @escaping @MainActor () async throws -> UUID?) {
        guard !saving else { return }
        saving = true
        Task {
            do {
                let destination = try await operation()
                complete(destination)
            } catch {
                saving = false
                switch error {
                case DeckError.pendingScan:
                    self.error = "Return to Scan and finish the outstanding cards before deleting this deck."
                case DeckError.staleDeck, InventoryError.staleCopy, InventoryError.missingCopy, InventoryError.invalidLocation:
                    self.error = "The deck or copy changed. Close this sheet and check the current details."
                case InventoryError.invalidDeckName:
                    self.error = "Enter a deck name."
                default:
                    self.error = "Your changes weren’t saved. Check your storage and try again."
                }
            }
        }
    }
}

private struct AvailableCards: View {
    let model: DeckModel
    let label: String
    let select: (DeckCard) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var results: [DeckCard] {
        let text = CardTextParser.normalizedTitle(search)
        guard !text.isEmpty else { return model.available }
        return model.available.filter { card in
            CardTextParser.normalizedTitle(card.printing.name).localizedCaseInsensitiveContains(text)
                || card.printing.printingLabel.localizedCaseInsensitiveContains(text)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Move to \(label)")
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button("Cancel") { dismiss() }
                        .frame(minHeight: 44)
                }
                TextField("Search Collection", text: $search)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .padding(12)
                    .background(Paper.raised, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("deck.search")
                Text("Choose one physical copy currently in Collection.")
                    .font(.subheadline)
                    .foregroundStyle(Paper.muted)
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 12)
            let cards = results
            if cards.isEmpty {
                Text(model.available.isEmpty ? "No loose copies in Collection." : "No matching copies.")
                    .foregroundStyle(Paper.muted)
                    .padding()
            } else {
                DeckCardHeading()
                LazyVStack(spacing: 0) {
                    ForEach(cards) { card in
                        DeckCardRow(card: card, loose: true, detail: model.disambiguation(for: card)) {
                            select(card)
                        }
                        Divider()
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Paper.ink)
        .background(Paper.background.ignoresSafeArea())
        .tint(Paper.forest)
        .preferredColorScheme(.light)
        .presentationDragIndicator(.visible)
    }
}
