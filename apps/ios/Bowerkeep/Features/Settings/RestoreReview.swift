import SwiftUI

struct RestoreReview: View {
    let actions: BackupActions
    let report: BackupInspection

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("VERIFIED BACKUP")
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(1.2)
                    .foregroundStyle(Paper.forest)
                Text("Review backup")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                CollectionPanel {
                    row(report.copies == 1 ? "1 physical copy" : "\(report.copies.formatted()) physical copies",
                        identifier: "restore.copies")
                    Divider()
                    row(report.decks == 1 ? "1 deck" : "\(report.decks.formatted()) decks", identifier: "restore.decks")
                    Divider()
                    row("Schema \(report.schemaVersion)", identifier: "restore.schema")
                }
                Text("Restoring replaces all cards, decks and settings and ends your current scan. A verified copy of your current collection stays on this iPhone for rollback.")
                    .font(.subheadline)
                    .foregroundStyle(Paper.muted)
                if !actions.scan.canReplaceCollection {
                    Text(actions.scan.edits.canReplace
                        ? "Finish the current scan and resolve any cards awaiting review before restoring."
                        : "Wait for the current changes to finish before restoring.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Paper.ochre)
                }
                Button("Replace collection", role: .destructive) {
                    Task { await actions.restore(report) }
                }
                .buttonStyle(CollectionButtonStyle())
                .disabled(!actions.scan.canReplaceCollection || actions.model.busy)
                .accessibilityIdentifier("restore.confirm")
                Button(role: .cancel) {
                    Task { await actions.model.cancel(report) }
                } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Paper.forest)
                .disabled(actions.model.busy)
                .accessibilityIdentifier("restore.cancel")
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 40)
        }
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .presentationCornerRadius(22)
    }

    private func row(_ label: String, identifier: String) -> some View {
        Text(label)
            .font(.body.monospacedDigit())
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .accessibilityIdentifier(identifier)
    }
}
