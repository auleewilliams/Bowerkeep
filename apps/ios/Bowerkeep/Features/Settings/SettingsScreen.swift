import SwiftUI

struct SettingsScreen: View {
    let settings: SettingsModel
    let backup: BackupActions
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var message: String?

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
                .disabled(backup.model.busy || saving)
                Text("Settings")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                CollectionPanel(heading: "SCANNING") {
                    CollectionMenu(
                        title: "Default condition", identifier: "settings.condition",
                        value: settings.defaultCondition, options: CardCondition.allCases, name: { $0.label }
                    ) { condition in
                        Task { await save(condition) }
                    }
                    .disabled(saving || backup.model.busy)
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
                }
                BackupPanel(actions: backup)
                    .disabled(saving)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .background(Paper.background.ignoresSafeArea())
        .navigationBarBackButtonHidden()
        .task { await load() }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Auto-add confidence gate").font(.subheadline.weight(.medium))
            Text("Below this, cards go to review").font(.caption).foregroundStyle(Paper.muted)
        }
    }

    private var gate: some View {
        Text(settings.confidenceGate, format: .number.precision(.fractionLength(2)))
            .font(.subheadline.monospaced().weight(.semibold))
            .fixedSize()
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
        guard !saving else { return }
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
