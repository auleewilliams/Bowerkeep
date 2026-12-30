import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Bowerkeep

@MainActor
struct CSVExportModelTests {
    private let date = Date(timeIntervalSinceReferenceDate: 424_242)

    @Test func fileActionsStayOccupiedFromPreparationUntilTheMatchingDismissal() async throws {
        let source = ObservedExport()
        let model = CSVExportModel(exporter: source)
        var preparations = 0
        source.onPrepare = { [weak model] in
            preparations += 1
            #expect(model?.preparing == true)
            #expect(model?.share == nil)
            #expect(model?.active == true)
        }
        #expect(!model.active)
        await model.prepare(at: date)
        let first = try #require(model.share)
        #expect(model.active)
        model.finish(first.id)
        #expect(!model.active)
        await model.prepare(at: date)
        let second = try #require(model.share)
        #expect(preparations == 2)
        model.finish(first.id)
        #expect(model.active)
        model.finish(second.id)
        #expect(!model.active)
    }

    @Test func shareOffersOnlyThePreparedCSVAndDoesNotFollowLaterEdits() async throws {
        let store = try AppDatabase()
        let model = CSVExportModel(exporter: store)
        let card = CardPrinting.fixture(name: "Élan, Keeper")
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        let expected = try await store.collectionCSV(at: date)
        await model.prepare(at: date)
        let first = try #require(model.share)
        #expect(first.provider.suggestedName == "Bowerkeep Collection.csv")
        #expect(first.provider.registeredTypeIdentifiers == [UTType.commaSeparatedText.identifier])
        #expect(!model.preparing)
        #expect(!model.failed)

        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        await model.prepare(at: date)
        #expect(model.share?.id == first.id)
        let received = try await contents(first.provider)
        #expect(received == expected)

        model.finish(first.id)
        #expect(model.share == nil)
        await model.prepare(at: date)
        let next = try #require(model.share)
        #expect(next.id != first.id)
        model.finish(first.id)
        #expect(model.share?.id == next.id)
        let current = try await store.collectionCSV(at: date)
        let updated = try await contents(next.provider)
        #expect(updated == current)
        #expect(updated != received)
        model.finish(next.id)
        #expect(model.share == nil)
    }

    @Test func settingsShareTheActiveCollectionThroughTheSameLocalServicesWithoutAnyNetwork() async throws {
        let store = try AppDatabase()
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates)
        let model = CSVExportModel(exporter: services.csv)
        _ = try await services.repository.add(
            .fixture(name: "Harvest Moon"), finish: .foil, condition: .nearMint, to: .collection, quantity: 3
        )
        await model.prepare(at: date)
        let share = try #require(model.share)
        let received = try await contents(share.provider)
        let expected = try await store.collectionCSV(at: date)
        #expect(received == expected)
        #expect(String(decoding: received, as: UTF8.self).contains("3,Harvest Moon,"))
        let lookups = await cards.requests
        let conversions = await rates.requests
        #expect(lookups.isEmpty && conversions.isEmpty)
    }

    @Test func aFailedExportCanBeRetriedWithoutOfferingAnyStaleData() async throws {
        let source = ExportDouble()
        let model = CSVExportModel(exporter: source)
        await model.prepare(at: date)
        #expect(model.failed)
        #expect(!model.active)
        #expect(!model.preparing)
        #expect(model.share == nil)
        await model.prepare(at: date)
        let retry = try #require(model.share)
        #expect(!model.failed)
        let bytes = try await contents(retry.provider)
        #expect(bytes == ExportDouble.bytes)
        let requested = await source.requested
        #expect(requested == [date, date])
    }

    @Test func cancellationDuringExportDoesNotOpenAShareOrReportAnError() async {
        let model = CSVExportModel(exporter: CancelledExport())
        let task = Task { await model.prepare(at: date) }
        await task.value
        #expect(task.isCancelled)
        #expect(!model.active)
        #expect(!model.preparing)
        #expect(!model.failed)
        #expect(model.share == nil)
    }

    private func contents(_ provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.commaSeparatedText.identifier) { data, error in
                if let error { continuation.resume(throwing: error) }
                else if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: InventoryError.invalidRecord) }
            }
        }
    }
}

@MainActor
private final class ObservedExport: CollectionCSVExporting {
    var onPrepare: @MainActor () -> Void = {}

    func collectionCSV(at date: Date) async throws -> Data {
        onPrepare()
        return ExportDouble.bytes
    }
}

private actor ExportDouble: CollectionCSVExporting {
    static let bytes = Data("quantity,card\r\n1,River Gate\r\n".utf8)
    private(set) var requested: [Date] = []

    func collectionCSV(at date: Date) throws -> Data {
        requested.append(date)
        if requested.count == 1 { throw InventoryError.invalidRecord }
        return Self.bytes
    }
}

private struct CancelledExport: CollectionCSVExporting {
    func collectionCSV(at date: Date) async throws -> Data {
        // Cancel only this test's child task, synchronously before returning its completed snapshot.
        withUnsafeCurrentTask { $0?.cancel() }
        return ExportDouble.bytes
    }
}
