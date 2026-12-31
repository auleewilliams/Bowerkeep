import SwiftUI

struct CollectionScreen: View {
    let model: CollectionModel
    private let settings: SettingsModel
    private let catalog: any PrintingCatalog
    private let artwork: any ArtworkProviding
    private let csv: any CollectionCSVExporting
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var searching: Bool
    @State private var loading = true
    @State private var showingFilters = false
    @Binding private var showingSettings: Bool
    private let backup: BackupActions
    @State private var adding = false
    @State private var selected: InventoryGroup?

    init(
        model: CollectionModel, catalog: any PrintingCatalog,
        artwork: any ArtworkProviding, settings: SettingsModel,
        showingSettings: Binding<Bool>, backup: BackupActions, csv: any CollectionCSVExporting
    ) {
        self.model = model
        _showingSettings = showingSettings
        self.backup = backup
        self.settings = settings
        self.catalog = catalog
        self.artwork = artwork
        self.csv = csv
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    if model.hasSnapshot {
                        searchBar
                        quickFilters
                    }
                    if model.needsRefresh {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.hasSnapshot
                                ? "Couldn’t refresh the collection. The list may be out of date."
                                : "Couldn’t read your collection. Try loading it again.")
                            Button("Reload collection") { Task { await reload() } }
                                .frame(minHeight: 44)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 18)
                    }
                    if loading {
                        ProgressView("Opening collection…").frame(maxWidth: .infinity).padding(.top, 48)
                    } else if model.hasSnapshot {
                        inventory
                    }
                }
                .padding(.bottom, 24)
            }
            .background(Paper.background.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await reload() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $selected) { group in
                CopyDetailScreen(model: CopyDetailModel(collection: model, group: group), artwork: artwork)
            }
            .navigationDestination(isPresented: $showingSettings) {
                SettingsScreen(settings: settings, backup: backup, csv: csv)
            }
            .sheet(isPresented: $showingFilters) { CollectionFilterSheet(model: model) }
            .sheet(isPresented: $adding) {
                CollectionEntry(model: model, catalog: catalog, settings: settings)
            }
        }
        .preference(key: LibraryTabsHidden.self, value: selected != nil || showingSettings)
        .task { await reload() }
        .tint(Paper.forest)
        .foregroundStyle(Paper.ink)
        .preferredColorScheme(.light)
    }

    private func reload() async {
        // A failed read leaves the prior groups visible and sets needsRefresh.
        try? await model.reload()
        loading = false
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    title.fixedSize()
                    Spacer(minLength: 10)
                    actions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    actions
                }
            }
            if model.hasSnapshot {
                let copies = model.copyCount == 1 ? "1 physical copy" : "\(model.copyCount.formatted()) physical copies"
                let prints = model.printingCount == 1 ? "1 printing" : "\(model.printingCount.formatted()) printings"
                Text("\(copies) · \(prints)".uppercased())
                    .font(.caption2.monospaced().weight(.medium))
                    .foregroundStyle(Paper.muted)
                    .accessibilityLabel("\(copies), \(prints)")
                    .accessibilityIdentifier("collection.total")
            }
        }
        .padding(.top, 5)
        .padding(.bottom, 14)
        .padding(.horizontal, 18)
    }

    private var title: some View {
        Text("Collection")
            .font(.system(.title, design: .serif, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                searching = false
                showingSettings = true
            } label: {
                Text("Settings")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("collection.settings")
            Button {
                searching = false
                adding = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Add a card manually")
            .accessibilityIdentifier("collection.add")
            .disabled(!model.hasSnapshot || model.needsRefresh)
        }
        .foregroundStyle(Paper.forest)
    }

    private var searchBar: some View {
        @Bindable var binding = model
        let filters = model.filters
        let advanced = filters.setCode != nil || filters.location != nil || filters.finish != nil || filters.condition != nil
        return HStack(spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Paper.muted).accessibilityHidden(true)
                TextField(
                    "Search cards", text: $binding.filters.search,
                    prompt: Text("Search cards").foregroundStyle(Paper.muted)
                )
                .focused($searching)
                .submitLabel(.search)
                .onSubmit { searching = false }
                .autocorrectionDisabled()
                .frame(minHeight: 46)
                .contentShape(Rectangle())
                .accessibilityIdentifier("collection.search")
                if !filters.search.isEmpty {
                    Button {
                        model.filters.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Clear search")
                    .foregroundStyle(Paper.muted)
                }
            }
            .font(.subheadline)
            .padding(.leading, 12)
            .frame(minHeight: 44)
            .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule).allowsHitTesting(false) }
            Button {
                searching = false
                showingFilters = true
            } label: {
                Image(systemName: advanced ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                    .font(.headline)
                    .foregroundStyle(advanced ? Paper.cream : Paper.forest)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(advanced ? Paper.forest : Paper.raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule) }
            }
            .accessibilityLabel(advanced ? "Change active filters" : "Filter copies")
            .accessibilityIdentifier("collection.filters")
        }
        .padding(.horizontal, 18)
    }

    private var quickFilters: some View {
        VStack(spacing: 2) {
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(CollectionFilters.Quick.allCases, id: \.self) { filter in
                        let active = model.filters.quick == filter
                        Button {
                            searching = false
                            model.filters.quick = filter
                        } label: {
                            Text(filter.label(threshold: model.threshold))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(active ? Paper.cream : Paper.muted)
                                .background(active ? Paper.forest : .clear, in: Capsule())
                                .overlay { Capsule().strokeBorder(active ? .clear : Paper.ink.opacity(0.18)) }
                                .frame(minWidth: 46, minHeight: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("collection." + filter.identifier)
                    }
                }
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)
            if model.filters != CollectionFilters() {
                HStack {
                    Text("\(model.visibleCount.formatted()) matching")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Paper.muted)
                    Spacer()
                    Button("Reset filters") {
                        searching = false
                        model.filters = CollectionFilters()
                    }
                    .frame(minHeight: 44)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Paper.forest)
                    .accessibilityIdentifier("collection.reset")
                }
                .padding(.horizontal, 18)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var inventory: some View {
        let groups = model.rows
        if groups.isEmpty {
            let empty = model.copyCount == 0 && model.filters == CollectionFilters()
            ContentUnavailableView(
                empty ? "Your collection is empty" : "No matching copies",
                systemImage: empty ? "rectangle.stack" : "line.3.horizontal.decrease.circle",
                description: Text(empty ? "Scan a card or use + to add an exact printing." : "Change your search or reset the filters.")
            )
            .padding(.top, 30)
        } else {
            LazyVStack(spacing: 0) {
                if textSize <= .xLarge {
                    CollectionColumnHeader()
                }
                ForEach(groups) { group in
                    let variant = model.variant(for: group.printing)
                    let identifier = group.printing.choiceIdentifier(disambiguate: variant != nil)
                    Button {
                        searching = false
                        selected = group
                    } label: {
                        CollectionRow(
                            group: group, variant: variant, location: model.name(of: group.location),
                            value: model.value(for: group), threshold: model.threshold
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection.row.\(identifier)")
                }
                Text("Indicative AUD per copy. A dash means the price is unavailable.")
                    .font(.footnote)
                    .foregroundStyle(Paper.muted)
                    .padding(18)
            }
        }
    }
}

private extension CollectionFilters.Quick {
    var identifier: String {
        switch self {
        case .all: "all"
        case .foil: "foil"
        case .highValue: "highValue"
        case .inDecks: "inDecks"
        }
    }

    func label(threshold: Int64) -> String {
        switch self {
        case .all: "All"
        case .foil: "Foil"
        case .highValue: CollectionText.thresholdLabel(threshold) + "+"
        case .inDecks: "In decks"
        }
    }
}
