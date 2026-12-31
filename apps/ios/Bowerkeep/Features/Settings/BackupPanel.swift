import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BackupActions {
    let model: BackupModel
    let scan: ScanSessionModel
    @Binding var document: BackupDocument?
    let didRestore: @MainActor () async -> Void

    var occupied: Bool {
        model.busy || model.exportURL != nil || model.inspection != nil || document != nil
    }

    func restore(_ report: BackupInspection) async {
        guard document == nil, model.inspection == report else { return }
        _ = await scan.replacingCollection {
            await model.confirm(report, didRestore: didRestore)
        }
    }
}

struct BackupPanel: View {
    let actions: BackupActions
    @Binding var choosing: Bool
    let available: @MainActor () -> Bool
    @State private var sharing = false
    @State private var reviewing = false

    private var model: BackupModel { actions.model }
    private var occupied: Bool {
        !available() || choosing || sharing || actions.occupied
    }

    private var incoming: BackupDocument? {
        // Keep the document queued while another Settings sheet owns presentation.
        guard available(), !choosing, !sharing, model.exportURL == nil,
              !model.busy || model.inspecting else { return nil }
        return actions.document
    }

    var body: some View {
        CollectionPanel(heading: "BACKUP") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Last backup").font(.subheadline.weight(.medium)).accessibilityHidden(true)
                Text(lastBackup)
                    .font(.caption.monospaced())
                    .foregroundStyle(Paper.muted)
                    .accessibilityLabel("Last backup, \(lastBackup)")
                    .accessibilityIdentifier("backup.last")
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(model.notice == .restored ? Paper.forest : Paper.ochre)
                        .padding(.top, 4)
                        .accessibilityIdentifier("backup.notice")
                }
                if model.busy { ProgressView("Working…").font(.footnote) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            createButton
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Button(action: choose) {
                    Text("Restore from backup…")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Paper.forest)
                .disabled(occupied)
                .accessibilityIdentifier("backup.restore")
                Text("Counts are shown for review first. The current database is kept as a rollback.")
                    .font(.caption)
                    .foregroundStyle(Paper.muted)
            }
            .padding(.horizontal, 14)
            .padding(.top, 3)
            .padding(.bottom, 14)
        }
        .task {
            if actions.document == nil { await model.load() }
        }
        .onChange(of: incoming, initial: true) { _, document in
            guard let document else { return }
            // Consume the request once the model can accept it. Clearing the
            // binding must not cancel an inspection already copying a file.
            Task { @MainActor in
                guard incoming == document else { return }
                actions.document = nil
                await model.inspect(document.url)
            }
        }
        .fileImporter(
            isPresented: $choosing,
            allowedContentTypes: [UTType(exportedAs: "au.com.leew.bowerkeep.backup", conformingTo: .data)]
        ) { result in
            Task { @MainActor in
                switch result {
                case .success(let url): actions.document = BackupDocument(url: url)
                case .failure: model.importFailed()
                }
            }
        }
        .sheet(isPresented: $reviewing) {
            if let report = model.inspection {
                RestoreReview(actions: actions, report: report)
                    .interactiveDismissDisabled()
            }
        }
        .sheet(isPresented: $sharing) {
            if let url = model.exportURL {
                BackupShareSheet(file: url) { completed in
                    guard model.exportURL == url else { return }
                    await model.finishSharing(url, completed: completed)
                    if model.exportURL == nil { sharing = false }
                }
                .interactiveDismissDisabled()
            }
        }
        .onChange(of: model.inspection, initial: true) { _, report in reviewing = report != nil }
    }

    private var createButton: some View {
        Button {
            Task {
                guard !occupied else { return }
                await model.create()
                sharing = model.exportURL != nil
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Create .bowerkeep backup").fixedSize()
                    Spacer(minLength: 0)
                    shareMethods.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        Text("Create .bowerkeep backup").fixedSize()
                        // Keep the file extension together at large text sizes.
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Create backup")
                            Text(verbatim: ".bowerkeep")
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    shareMethods
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 48)
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Paper.forest)
        .accessibilityLabel("Create .bowerkeep backup")
        .accessibilityValue(Text(model.exportURL?.lastPathComponent ?? ""))
        .accessibilityHint("Check integrity, then share with Files or AirDrop")
        .accessibilityIdentifier("backup.create")
        .disabled(occupied)
    }

    private var shareMethods: some View {
        Text("Files · AirDrop").font(.caption).foregroundStyle(Paper.muted)
    }

    private var lastBackup: String {
        guard let receipt = model.lastBackup else { return "No backup yet" }
        let stamp = receipt.createdAt.formatted(date: .abbreviated, time: .shortened)
        let quantity = receipt.copies == 1 ? "1 copy" : "\(receipt.copies.formatted()) copies"
        return "\(stamp) · \(quantity) · Integrity OK".uppercased()
    }

    private var notice: String? {
        switch model.notice {
        case .exportFailed: "Couldn’t prepare a verified backup. Check available storage and try again."
        case .receiptUnavailable: "The last backup details are unavailable."
        case .invalidBackup: "Couldn’t verify this backup. Choose a compatible .bowerkeep file. Your collection is unchanged."
        case .restoreFailed: "Couldn’t restore this backup. Reopen Bowerkeep to check the original collection."
        case .restored: "Collection restored. Your previous collection was kept for rollback."
        case nil: nil
        }
    }

    private func choose() {
        guard !occupied else { return }
        #if DEBUG
        if let example = ExampleCollection.selectedBackup {
            actions.document = BackupDocument(url: example)
            return
        }
        #endif
        choosing = true
    }
}

private struct BackupShareSheet: UIViewControllerRepresentable {
    let file: URL
    let finish: @MainActor @Sendable (Bool) async -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            let success = completed && error == nil
            Task { @MainActor in await finish(success) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
