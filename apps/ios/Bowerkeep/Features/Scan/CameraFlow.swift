import SwiftUI

/// One sheet owns a decision until it is saved, deferred or discarded. Changes of
/// content inside the sheet cannot briefly resume the underlying capture session.
struct CameraFlow: View {
    let model: ScanCameraModel
    let session: ScanSessionModel
    let catalog: any PrintingCatalog
    let artwork: any ArtworkProviding
    @State private var configuring = false
    @State private var search: ScanSessionModel.ManualSelection?
    @State private var choosing = false

    private var presented: Bool { session.needsChoice || configuring || search != nil }

    private var sheet: Binding<Bool> {
        Binding(get: { presented }, set: { visible in
            if !visible {
                configuring = false
                search?.cancel()
                search = nil
            }
        })
    }

    var body: some View {
        Group {
            if session.showingSummary {
                ScanSummary(session: session)
            } else if session.prepared {
                CameraScreen(model: model, session: session, paused: presented) {
                    model.stop()
                    search = session.manualSelection()
                } configure: {
                    model.stop()
                    configuring = true
                }
            } else if let message = session.message {
                ContentUnavailableView {
                    Label("Couldn’t start scanning", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await session.prepare() } }
                }
            } else {
                ProgressView("Preparing scan…")
            }
        }
        .task { await session.prepare() }
        .sheet(isPresented: sheet) {
            Group {
                if configuring {
                    ScanConfiguration(session: session) { configuring = false }
                } else if let search {
                    ManualSearchSheet(catalog: catalog, close: {
                        guard self.search === search else { return }
                        search.cancel()
                        self.search = nil
                    }) { card in
                        guard self.search === search, !choosing else { return }
                        choosing = true
                        Task {
                            await search.choose(card)
                            if self.search === search { self.search = nil }
                            choosing = false
                        }
                    }
                    .id(ObjectIdentifier(search))
                    .disabled(choosing)
                } else if session.needsChoice {
                    let actions = session.decisionActions
                    ScanDecisionSheet(session: session, actions: actions, artwork: artwork) {
                        if actions.isCurrent, search == nil { search = session.manualSelection() }
                    }
                    .id(actions.promptID)
                }
            }
            .interactiveDismissDisabled(session.needsChoice || choosing)
            .presentationCornerRadius(22)
            .presentationDragIndicator(.visible)
            .preferredColorScheme(.light)
        }
    }
}

private struct ScanConfiguration: View {
    let session: ScanSessionModel
    let close: () -> Void
    @State private var destination: InventoryLocation
    @State private var condition: CardCondition

    init(session: ScanSessionModel, close: @escaping () -> Void) {
        self.session = session
        self.close = close
        _destination = State(initialValue: session.destination)
        _condition = State(initialValue: session.condition)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ScanHeading(
                        label: "SCAN SESSION", title: "Where to file",
                        detail: "All cards in this session use the same destination and default condition."
                    )
                    VStack(spacing: 0) {
                        row("Collection", selected: destination == .collection, id: "scan.destination.collection") {
                            destination = .collection
                        }
                        ForEach(session.decks) { deck in
                            Divider()
                            row(deck.name, selected: destination == .deck(deck.id), id: "scan.destination.\(deck.name)") {
                                destination = .deck(deck.id)
                            }
                        }
                    }
                    .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
                    Text("DEFAULT CONDITION")
                        .font(.caption2.monospaced().weight(.medium))
                        .tracking(1.1)
                        .foregroundStyle(Paper.muted)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(CardCondition.allCases, id: \.self) { value in
                            if value != .nearMint { Divider() }
                            row(value.label, selected: condition == value, id: "scan.condition.\(value.rawValue)") {
                                condition = value
                            }
                        }
                    }
                    .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
            }
            Button("Apply") {
                session.configure(destination: destination, condition: condition)
                close()
            }
            .buttonStyle(ScanAction())
            .accessibilityIdentifier("scan.apply")
            .padding(20)
        }
        .foregroundStyle(Paper.ink)
        .background(Paper.background.ignoresSafeArea())
        .presentationDetents([.fraction(0.75), .large])
    }

    private func row(_ name: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Paper.forest : Paper.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 50)
            .padding(.horizontal, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
