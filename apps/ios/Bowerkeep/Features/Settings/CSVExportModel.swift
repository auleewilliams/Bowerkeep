import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class CSVExportModel {
    struct Share: Identifiable {
        let id = UUID()
        let provider: NSItemProvider
    }

    private let exporter: any CollectionCSVExporting
    private(set) var preparing = false
    private(set) var share: Share?
    private(set) var failed = false

    var active: Bool { preparing || share != nil }

    init(exporter: any CollectionCSVExporting) {
        self.exporter = exporter
    }

    func prepare(at date: Date = .now) async {
        guard !active, !Task.isCancelled else { return }
        preparing = true
        failed = false
        defer { preparing = false }
        do {
            let bytes = try await exporter.collectionCSV(at: date)
            try Task.checkCancellation()
            // iOS can request the data more than once. Every request receives the
            // same snapshot, without creating a temporary file in the app container.
            let provider = NSItemProvider()
            provider.suggestedName = "Bowerkeep Collection.csv"
            provider.registerDataRepresentation(
                forTypeIdentifier: UTType.commaSeparatedText.identifier, visibility: .all
            ) { completion in
                completion(bytes, nil)
                return nil
            }
            share = Share(provider: provider)
        } catch is CancellationError {
            return
        } catch {
            failed = !Task.isCancelled
        }
    }

    func finish(_ id: UUID) {
        guard share?.id == id else { return }
        share = nil
    }
}
