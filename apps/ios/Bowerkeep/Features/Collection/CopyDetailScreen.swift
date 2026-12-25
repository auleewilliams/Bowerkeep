import SwiftUI

struct CopyDetailScreen: View {
    @State private var model: CopyDetailModel
    let artwork: any ArtworkProviding
    @State private var editing: OwnedCardCopy?
    @State private var moving: OwnedCardCopy?
    @State private var deleting: OwnedCardCopy?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    init(model: CopyDetailModel, artwork: any ArtworkProviding) {
        _model = State(initialValue: model)
        self.artwork = artwork
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                navigation
                header
                if let copy = model.selected {
                    facts(copy)
                    if model.actionTarget == nil {
                        Text("Showing another copy. Select a physical copy below to edit, move or delete it.")
                            .font(.callout)
                            .accessibilityIdentifier("detail.selectCopy")
                    }
                } else if !model.copies.isEmpty {
                    Text("Select a physical copy to edit, move or delete it.")
                        .font(.callout)
                } else if model.busy {
                    ProgressView("Loading copies…")
                } else if model.notice != .reload {
                    Text("No remaining copies of this printing.")
                }
                if !model.copies.isEmpty { copies }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let notice = model.notice {
                    Text(notice.message)
                        .accessibilityIdentifier("detail.notice")
                        .foregroundStyle(Paper.ochre)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                    if notice == .reload {
                        Button("Reload copies") { Task { await model.load() } }
                            .frame(minHeight: 44)
                            .padding(.horizontal, 18)
                    }
                }
                if let copy = model.actionTarget { actions(copy) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Paper.background)
        }
        .background(Paper.background.ignoresSafeArea())
        .navigationBarBackButtonHidden()
        .task { await model.load() }
        .onDisappear { model.collection.dismissUndo(for: model.actionTarget) }
        .sheet(item: $moving) { copy in
            MoveCopySheet(card: model.printing, copy: copy, collection: model.collection) { destination in
                moving = nil
                Task {
                    guard model.actionTarget == copy else { return }
                    await model.move(to: destination)
                }
            }
        }
        .sheet(item: $editing) { copy in
            EditCopySheet(card: model.printing, copy: copy) { finish, condition in
                editing = nil
                Task {
                    guard model.actionTarget == copy else { return }
                    await model.edit(finish: finish, condition: condition)
                }
            }
        }
        .alert("Delete this copy?", isPresented: deleteConfirmation, presenting: deleting) { copy in
            Button("Delete copy", role: .destructive) {
                Task {
                    guard model.actionTarget == copy else { return }
                    await model.delete()
                    if model.copies.isEmpty && model.notice == nil { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { copy in
            Text("Remove copy \(copy.shortID) of \(model.printing.name) from \(model.collection.name(of: copy.location))?")
        }
    }

    private var deleteConfirmation: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var navigation: some View {
        HStack {
            Button { dismiss() } label: {
                Label("Collection", systemImage: "arrow.left").frame(minHeight: 44)
            }
            .accessibilityIdentifier("detail.back")
            Spacer()
            Button("Edit") { editing = model.actionTarget }
                .frame(minWidth: 44, minHeight: 44)
                .disabled(model.busy || model.actionTarget == nil)
                .accessibilityIdentifier("detail.edit")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Paper.forest)
    }

    private var header: some View {
        let card = model.printing
        let layout = textSize > .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return layout {
            PrintingArtwork(card: card, artwork: artwork)
            VStack(alignment: .leading, spacing: 6) {
                Text(card.name)
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(card.typeLine).font(.caption).foregroundStyle(Paper.muted)
                Text("EXACT PRINTING")
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(1)
                    .foregroundStyle(Paper.muted)
                    .padding(.top, 6)
                Text(card.setName).font(.subheadline)
                Text(card.printingLabel).font(.footnote.monospaced())
                if let edition = model.collection.variant(for: card) ?? card.editionDescription {
                    Text(edition)
                        .font(.caption.monospaced())
                        .foregroundStyle(Paper.muted)
                        .accessibilityIdentifier("detail.edition")
                }
                if let copy = model.selected {
                    Text("\(copy.finish.label) · \(copy.condition.label)").font(.footnote.monospaced())
                }
            }
        }
    }

    private func facts(_ copy: OwnedCardCopy) -> some View {
        let value = model.collection.value(for: copy)
        let high = value?.audMinorUnits.map { $0 >= model.collection.threshold } ?? false
        return CollectionPanel {
            fact("Indicative value", CollectionText.aud(value?.audMinorUnits), high: high)
            if let price = value?.price, let rate = value?.rate, value?.audMinorUnits != nil {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(price.source) USD · \(price.retrievedAt.formatted(date: .abbreviated, time: .shortened))")
                    // The provider quotes a calendar day, stored at midnight UTC.
                    Text("\(rate.source) · \(rate.effectiveAt.formatted(.iso8601.year().month().day()))")
                        .accessibilityIdentifier("detail.rate")
                }
                .font(.caption)
                .foregroundStyle(Paper.muted)
                .padding(.horizontal, 14).padding(.bottom, 12)
            }
            if value?.isStale == true, value?.audMinorUnits != nil {
                Text("Cached value may be out of date.")
                    .font(.footnote).foregroundStyle(Paper.muted)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            Divider()
            fact("Physical copies", model.copies.count.formatted())
            Divider()
            fact("Location", model.collection.name(of: copy.location))
        }
    }

    private func fact(_ name: String, _ value: String, high: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(name).fixedSize()
                Spacer(minLength: 0)
                Text(value).fontWeight(.semibold).foregroundStyle(high ? Paper.ochre : Paper.ink).fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(name)
                Text(value).fontWeight(.semibold).foregroundStyle(high ? Paper.ochre : Paper.ink)
            }
        }
        .font(.subheadline.monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var copies: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("COPIES — EACH TRACKED SEPARATELY")
                .font(.caption2.monospaced().weight(.medium))
                .tracking(0.8)
                .foregroundStyle(Paper.muted)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.copies) { copy in
                copyRow(copy)
            }
        }
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule).allowsHitTesting(false) }
    }

    private func copyRow(_ copy: OwnedCardCopy) -> some View {
        let chosen = model.actionTarget?.id == copy.id
        let location = model.collection.name(of: copy.location)
        return Button {
            model.select(copy.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chosen ? Paper.forest : Paper.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text("COPY \(copy.shortID)").font(.caption2.monospaced().weight(.medium))
                    Text("\(copy.finish.label) · \(copy.condition.label)")
                        .font(.caption.monospaced())
                        .foregroundStyle(Paper.muted)
                    if copy.isCommander { Text("COMMANDER").font(.caption2.monospaced()).foregroundStyle(Paper.forest) }
                    if textSize > .xLarge { Text(location).font(.callout) }
                }
                Spacer(minLength: 0)
                if textSize <= .xLarge {
                    Text(location).font(.caption.weight(.semibold)).multilineTextAlignment(.trailing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(chosen ? Paper.forest.opacity(0.07) : .clear)
            .overlay(alignment: .top) { Paper.ink.opacity(0.07).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
        .accessibilityLabel("Copy \(copy.shortID), \(copy.finish.label), \(copy.condition.label), \(location)\(copy.isCommander ? ", commander" : "")")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("detail.copy." + copy.id.uuidString)
    }

    private func actions(_ copy: OwnedCardCopy) -> some View {
        VStack(spacing: 10) {
            if model.canUndoMove {
                HStack(spacing: 12) {
                    Text("Moved to \(model.collection.name(of: copy.location)).").foregroundStyle(Paper.cream)
                    Spacer(minLength: 0)
                    Button("Undo") { Task { await model.undoMove() } }
                        .frame(minHeight: 44)
                        .foregroundStyle(Paper.brass)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("move.undo")
                }
                .font(.footnote)
                .padding(.horizontal, 15)
                .padding(.vertical, 4)
                .background(Paper.ink, in: RoundedRectangle(cornerRadius: 12))
            }
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Button("Move…") { moving = copy }
                    .buttonStyle(CollectionButtonStyle())
                    .accessibilityIdentifier("detail.move")
                Button("Delete", role: .destructive) { deleting = copy }
                    .buttonStyle(CollectionButtonStyle(prominent: false))
                    .accessibilityIdentifier("detail.delete")
            }
        }
        .disabled(model.busy)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Paper.background)
    }
}

private extension OwnedCardCopy {
    var shortID: String { String(id.uuidString.prefix(8)) }
}

private struct PrintingArtwork: View {
    let card: CardPrinting
    let artwork: any ArtworkProviding
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Paper.forest.opacity(0.08))
                RoundedRectangle(cornerRadius: 6).strokeBorder(Paper.forest.opacity(0.2)).padding(7)
                Image(systemName: "rectangle.stack").font(.title).foregroundStyle(Paper.forest)
            }
        }
        .frame(width: 132, height: 184)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: card) {
            image = nil
            guard let data = await artwork.artwork(for: card), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}
