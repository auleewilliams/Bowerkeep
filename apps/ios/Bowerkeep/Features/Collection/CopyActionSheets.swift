import SwiftUI

struct MoveCopySheet: View {
    let card: CardPrinting
    let copy: OwnedCardCopy
    let collection: CollectionModel
    let move: (InventoryLocation) -> Void

    var body: some View {
        CollectionSheet(eyebrow: "MOVE ONE COPY", title: card.name) {
            Text("Moving changes the copy’s location. It does not create a duplicate.")
                .font(.subheadline)
                .foregroundStyle(Paper.muted)
            if copy.isCommander {
                Text("Moving this commander removes its commander designation.")
                    .font(.footnote)
                    .foregroundStyle(Paper.ochre)
            }
            ForEach(collection.destinations, id: \.self) { destination in
                let name = collection.name(of: destination)
                let count = collection.count(at: destination)
                let current = copy.location == destination
                Button { move(destination) } label: {
                    HStack(spacing: 12) {
                        Text(name).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        if current { Image(systemName: "checkmark").foregroundStyle(Paper.forest) }
                        Text(count == 1 ? "1 card" : "\(count.formatted()) cards")
                            .font(.caption.monospaced())
                            .foregroundStyle(Paper.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(current)
                .accessibilityAddTraits(current ? .isSelected : [])
                .accessibilityIdentifier("move." + name)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct EditCopySheet: View {
    let card: CardPrinting
    let save: (CardFinish, CardCondition) -> Void
    @State private var finish: CardFinish
    @State private var condition: CardCondition

    init(card: CardPrinting, copy: OwnedCardCopy, save: @escaping (CardFinish, CardCondition) -> Void) {
        self.card = card
        self.save = save
        _finish = State(initialValue: copy.finish)
        _condition = State(initialValue: copy.condition)
    }

    var body: some View {
        CollectionSheet(eyebrow: "EDIT ONE COPY", title: card.name) {
            Text(card.printingLabel).font(.footnote.monospaced()).foregroundStyle(Paper.muted)
            CollectionPanel {
                CollectionMenu(
                    title: "Finish", identifier: "edit.finish", value: finish,
                    options: card.orderedFinishes, name: { $0.label }
                ) { finish = $0 }
                Divider()
                CollectionMenu(
                    title: "Condition", identifier: "edit.condition", value: condition,
                    options: CardCondition.allCases, name: { $0.label }
                ) { condition = $0 }
            }
            Button("Save changes") { save(finish, condition) }
                .buttonStyle(CollectionButtonStyle())
                .accessibilityIdentifier("edit.save")
        }
        .presentationDetents([.medium, .large])
    }
}
