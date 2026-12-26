import SwiftUI

/// Keep the prepared snapshot alive only while the activity sheet can request it.
struct CSVExportPanel: View {
    @State private var model: CSVExportModel
    @State private var preparing: Task<Void, Never>?
    @State private var presented: CSVExportModel.Share?

    init(exporter: any CollectionCSVExporting) {
        _model = State(initialValue: CSVExportModel(exporter: exporter))
    }

    var body: some View {
        CollectionPanel(heading: "EXPORT") {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: export) {
                    HStack {
                        Text("Export CSV")
                        Spacer()
                        if model.preparing {
                            ProgressView().tint(Paper.forest)
                        } else {
                            Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Paper.forest)
                .disabled(preparing != nil || model.share != nil)
                .accessibilityLabel("Export CSV")
                .accessibilityValue(Text(model.share?.provider.suggestedName ?? ""))
                .accessibilityHint("Share an inventory snapshot. Use a Bowerkeep backup to restore your collection.")
                .accessibilityIdentifier("settings.exportCSV")
                Text("For inspection and sharing. Not a restore format.")
                    .font(.caption)
                    .foregroundStyle(Paper.muted)
                if model.failed {
                    Text("Couldn’t prepare the CSV. Check your collection and try again.")
                        .font(.footnote)
                        .foregroundStyle(Paper.ochre)
                        .accessibilityIdentifier("settings.csvError")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
        .onDisappear { preparing?.cancel() }
        .sheet(item: $presented, onDismiss: finish) { share in
            CSVActivitySheet(provider: share.provider)
        }
    }

    private func export() {
        guard preparing == nil, model.share == nil else { return }
        preparing = Task {
            defer { preparing = nil }
            await model.prepare()
            if Task.isCancelled {
                finish()
            } else {
                presented = model.share
            }
        }
    }

    private func finish() {
        if let share = model.share { model.finish(share.id) }
    }
}

private struct CSVActivitySheet: UIViewControllerRepresentable {
    let provider: NSItemProvider

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let name = provider.suggestedName
        configuration.metadataProvider = { key in key == .title ? name : nil }
        return UIActivityViewController(activityItemsConfiguration: configuration)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
