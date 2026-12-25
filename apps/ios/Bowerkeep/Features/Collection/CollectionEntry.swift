import SwiftUI

struct CollectionEntry: View {
    let model: CollectionModel
    let catalog: any CardCatalog
    let settings: SettingsModel
    @State private var printing: CardPrinting?

    var body: some View {
        if let printing {
            AddCopiesScreen(model: model, card: printing, settings: settings) {
                self.printing = nil
            }
        } else {
            ManualSearchSheet(catalog: catalog) { choice in printing = choice }
        }
    }
}

private struct AddCopiesScreen: View {
    let model: CollectionModel
    let card: CardPrinting
    let settings: SettingsModel
    let changePrinting: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var finish: CardFinish?
    @State private var condition: CardCondition?
    @State private var location = InventoryLocation.collection
    @State private var quantity = 1
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        CollectionSheet(eyebrow: "ADD PHYSICAL COPIES", title: card.name) {
            VStack(alignment: .leading, spacing: 5) {
                Text(card.setName).font(.subheadline)
                Text(card.printingLabel).font(.caption.monospaced()).foregroundStyle(Paper.muted)
                if let edition = model.variant(for: card) ?? card.editionDescription {
                    Text(edition)
                        .font(.caption.monospaced())
                        .foregroundStyle(Paper.muted)
                        .accessibilityIdentifier("entry.edition")
                }
                Button("Change printing", action: changePrinting)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            CollectionPanel {
                CollectionMenu(
                    title: "Finish", identifier: "entry.finish", value: finish,
                    options: card.orderedFinishes.map { Optional($0) }, name: { $0?.label ?? "Choose finish" }
                ) { finish = $0 }
                Divider()
                CollectionMenu(
                    title: "Condition", identifier: "entry.condition", value: condition,
                    options: CardCondition.allCases.map { Optional($0) }, name: { $0?.label ?? "Choose condition" }
                ) { condition = $0 }
                Divider()
                CollectionMenu(
                    title: "Location", identifier: "entry.location", value: location,
                    options: model.destinations, name: { model.name(of: $0) }
                ) { location = $0 }
                Divider()
                quantityEditor
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(Paper.ochre)
            }
            Button(quantity == 1 ? "Add 1 copy" : "Add \(quantity) copies") {
                Task { await save() }
            }
            .buttonStyle(CollectionButtonStyle())
            .accessibilityIdentifier("entry.save")
            .disabled(finish == nil || condition == nil)
            .opacity(finish == nil || condition == nil ? 0.6 : 1)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task {
            if card.finishes.count == 1 { finish = card.orderedFinishes.first }
            do {
                try await settings.load()
                if condition == nil { condition = settings.defaultCondition }
            } catch {
                message = "Couldn’t load your default. Choose a condition to continue."
            }
        }
    }

    private var quantityEditor: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text("Quantity").font(.subheadline.weight(.medium)).fixedSize()
                Spacer()
                counter.fixedSize()
            }
            VStack(alignment: .leading) {
                Text("Quantity").font(.subheadline.weight(.medium))
                counter
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var counter: some View {
        HStack(spacing: 6) {
            Button { quantity -= 1 } label: {
                Image(systemName: "minus.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Decrease quantity")
            .accessibilityIdentifier("entry.decrease")
            .disabled(quantity == 1)
            Text(quantity.formatted()).font(.body.monospaced().weight(.semibold))
            Button { quantity += 1 } label: {
                Image(systemName: "plus.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Increase quantity")
            .accessibilityIdentifier("entry.increase")
        }
        .font(.title2)
    }

    private func save() async {
        guard !saving, let finish, let condition else { return }
        saving = true
        do {
            _ = try await model.add(card, finish: finish, condition: condition, to: location, quantity: quantity)
            model.filters = CollectionFilters()
            dismiss()
        } catch {
            saving = false
            message = "Couldn’t add these copies. Check the printing, finish and location."
        }
    }
}
