import SwiftUI

struct ManualSearchSheet: View {
    private enum Method { case name, printing }
    private enum Field { case name, set, number }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Field?
    @State private var method = Method.name
    @State private var model: ManualSearchModel
    @State private var task: Task<Void, Never>?
    private let close: (() -> Void)?
    private let choose: ((CardPrinting) -> Void)?

    init(catalog: any PrintingCatalog, close: (() -> Void)? = nil, choose: ((CardPrinting) -> Void)? = nil) {
        _model = State(initialValue: ManualSearchModel(catalog: catalog))
        self.close = close
        self.choose = choose
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heading
                Picker("Search by", selection: $method) {
                    Text("Name").tag(Method.name)
                    Text("Set and number").tag(Method.printing)
                }
                .pickerStyle(.segmented)
                .onChange(of: method) { _, _ in
                    cancelSearch()
                    focused = nil
                }
                inputs
                Button(action: submit) {
                    HStack {
                        if model.searching { ProgressView().tint(Paper.cream) }
                        Text(model.searching ? "Searching…" : "Search")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(Paper.cream)
                    .background(model.canSearch ? Paper.forest : Paper.muted, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(!model.canSearch)
                .accessibilityIdentifier("search.submit")
                results
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 46)
        }
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .tint(Paper.forest)
        .preferredColorScheme(.light)
        .scrollDismissesKeyboard(.interactively)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
        .onDisappear(perform: cancelSearch)
    }

    private var heading: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("CARD CATALOGUE")
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(1.1)
                    .foregroundStyle(Paper.muted)
                Text("Search manually")
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            Button {
                if let close { close() } else { dismiss() }
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(Paper.raised, in: Circle())
            }
            .accessibilityLabel("Close search")
            .accessibilityIdentifier("search.close")
        }
    }

    @ViewBuilder private var inputs: some View {
        @Bindable var model = model
        if method == .name {
            input("Card name", text: $model.query, field: .name, id: "search.query")
        } else {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
            layout {
                input("Set code", text: $model.setCode, field: .set, id: "search.set")
                input("Collector number", text: $model.collectorNumber, field: .number, id: "search.number")
            }
        }
    }

    private func input(_ label: String, text: Binding<String>, field: Field, id: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .accessibilityHidden(true)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(field == .name ? .body : .body.monospaced())
                .textInputAutocapitalization(field == .set ? .characters : .never)
                .autocorrectionDisabled()
                .focused($focused, equals: field)
                .submitLabel(field == .set ? .next : .search)
                .onSubmit {
                    if field == .set { focused = .number } else { submit() }
                }
                .accessibilityLabel(label)
                .accessibilityIdentifier(id)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(focused == field ? Paper.forest : Paper.rule)
                        .allowsHitTesting(false)
                }
        }
    }

    @ViewBuilder private var results: some View {
        if let message = model.message {
            Text(explanation(for: message))
                .font(.callout)
                .foregroundStyle(Paper.muted)
                .accessibilityIdentifier("search.message")
        }
        if !model.matches.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("MATCHING PRINTINGS")
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(1)
                    .foregroundStyle(Paper.muted)
                    .accessibilityAddTraits(.isHeader)
                if model.stale {
                    Label("Some cached details may be out of date.", systemImage: "clock")
                        .font(.footnote)
                        .foregroundStyle(Paper.ochre)
                }
                let variants = Dictionary(grouping: model.matches, by: \.printingLabel)
                ForEach(model.matches) { card in
                    resultRow(card, variants: variants[card.printingLabel] ?? [])
                }
            }
        }
    }

    private func resultRow(_ card: CardPrinting, variants: [CardPrinting]) -> some View {
        let detail = card.variantDescription(in: variants)
        let identifier = card.choiceIdentifier(disambiguate: detail != nil)
        let label = "\(card.name), \(card.setName), \(card.printingLabel)" + (detail.map { ", \($0)" } ?? "")
        return VStack(alignment: .leading, spacing: 5) {
            Text(card.name)
                .font(.system(.body, design: .serif, weight: .semibold))
            Text(card.setName).font(.subheadline).foregroundStyle(Paper.muted)
            Text(verbatim: card.printingLabel)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(Paper.forest)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(Paper.muted)
            }
            if let choose {
                Button("Choose this printing") {
                    guard !model.searching, model.matches.contains(card) else { return }
                    choose(card)
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .disabled(model.searching || !card.isSelectable)
                .accessibilityLabel("Choose \(label)")
                .accessibilityIdentifier("search.choose.\(identifier)")
            }
            if model.canExpand(card) {
                Button("View all printings") {
                    task?.cancel()
                    task = Task { await model.viewAllPrintings(of: card) }
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .disabled(model.searching)
                .accessibilityLabel("View all printings of \(label)")
                .accessibilityIdentifier("search.viewAll.\(identifier)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    private func explanation(for message: ManualSearchModel.Message) -> String {
        switch message {
        case .invalidQuery:
            "Use letters and digits for the set code. Enter the collector number before the slash, including any suffix."
        case .noResults:
            "No matching printing found. Check the name or try the set and collector number."
        case .incomplete:
            "Couldn’t load every printing. You can still choose a listed printing or try again."
        case .unavailable:
            "The catalogue is unavailable. Check your connection and try again."
        }
    }

    private func submit() {
        guard model.canSearch else { return }
        focused = nil
        task?.cancel()
        task = Task { await model.search() }
    }

    private func cancelSearch() {
        task?.cancel()
        task = nil
        model.reset()
    }
}
