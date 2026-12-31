import SwiftUI

struct SettingsScreen: View {
    let settings: SettingsModel
    let backup: BackupActions
    @State private var csv: CSVExportModel
    @State private var choosingBackup = false
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var message: String?
    @State private var editingThreshold = false

    init(settings: SettingsModel, backup: BackupActions, csv: any CollectionCSVExporting) {
        self.settings = settings
        self.backup = backup
        _csv = State(initialValue: CSVExportModel(exporter: csv))
    }

    private var occupied: Bool {
        saving || editingThreshold || choosingBackup || backup.occupied || csv.active
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    dismiss()
                } label: {
                    Label("Collection", systemImage: "arrow.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("settings.done")
                .disabled(occupied)
                Text("Settings")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                CollectionPanel(heading: "SCANNING") {
                    threshold
                        .disabled(occupied)
                    Divider()
                    CollectionMenu(
                        title: "Default condition", identifier: "settings.condition",
                        value: settings.defaultCondition, options: CardCondition.allCases, name: { $0.label }
                    ) { condition in
                        Task { await save(condition) }
                    }
                    .disabled(occupied)
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            explanation.fixedSize()
                            Spacer()
                            gate
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            explanation
                            gate
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                }
                if let message {
                    Text(message).font(.callout).foregroundStyle(Paper.ochre)
                    Button("Reload settings") { Task { await load() } }
                        .frame(minHeight: 44)
                        .disabled(occupied)
                }
                BackupPanel(actions: backup, choosing: $choosingBackup) {
                    !saving && !editingThreshold && !csv.active
                }
                CSVExportPanel(model: csv) { !occupied }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .background(Paper.background.ignoresSafeArea())
        .navigationBarBackButtonHidden()
        .task {
            await load()
            if settings.thresholdUnavailable { try? await settings.loadThreshold() }
        }
        .sheet(isPresented: $editingThreshold) { ThresholdSheet(settings: settings) }
    }

    private var threshold: some View {
        let amount = CollectionText.aud(settings.threshold)
        let label = settings.thresholdUnavailable ? "Unreadable threshold. Using \(amount)" : amount
        return Button { editingThreshold = true } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text("High-value threshold").fixedSize()
                    Spacer(minLength: 0)
                    Text(label).monospaced().foregroundStyle(Paper.forest).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("High-value threshold")
                    Text(label).monospaced().foregroundStyle(Paper.forest)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Paper.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("High-value threshold, \(label)")
        .accessibilityIdentifier("settings.threshold")
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Auto-add confidence gate").font(.subheadline.weight(.medium))
            Text("Below this, cards go to review").font(.caption).foregroundStyle(Paper.muted)
        }
        .accessibilityHidden(true)
    }

    private var gate: some View {
        let amount = settings.confidenceGate.formatted(.number.precision(.fractionLength(2)))
        return Text(verbatim: amount)
            .font(.subheadline.monospaced().weight(.semibold))
            .fixedSize()
            .accessibilityLabel("Auto-add confidence gate, \(amount). Below this, cards go to review.")
            .accessibilityIdentifier("settings.confidence")
    }

    private func load() async {
        do {
            try await settings.load()
            message = nil
        } catch {
            message = "Couldn’t read the saved condition."
        }
    }

    private func save(_ condition: CardCondition) async {
        guard !occupied else { return }
        saving = true
        defer { saving = false }
        do {
            try await settings.setDefaultCondition(condition)
            message = nil
        } catch {
            message = "The default condition couldn’t be saved. Your previous choice is unchanged."
        }
    }
}
