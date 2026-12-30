import Foundation
import GRDB
import TabularData
import Testing
@testable import Bowerkeep

/// Every row is read back with Apple's independent CSV reader. Use strings so it
/// cannot turn a collector number into an integer or a timestamp into a local date.
struct CollectionCSVTests {
    private let now = Date(timeIntervalSince1970: 1_704_196_800.125)
    private let headers = [
        "quantity", "card", "set", "set_name", "collector_number", "finish", "condition",
        "location", "location_type", "deck_number", "commander", "scryfall_id", "usd", "indicative_aud",
        "price_timestamp", "price_status", "aud_status", "price_source",
        "aud_per_usd", "rate_status", "rate_source", "rate_effective", "rate_timestamp"
    ]

    private typealias Record = [String: String]

    private func read(_ data: Data) throws -> [Record] {
        let types = Dictionary(uniqueKeysWithValues: headers.map { ($0, CSVType.string) })
        let options = CSVReadingOptions(nilEncodings: [""], usesQuoting: true, usesEscaping: false)
        let table = try DataFrame(csvData: data, types: types, options: options)
        let names = table.columns.map(\.name)
        try #require(names == headers)
        return table.rows.map { row in
            Dictionary(uniqueKeysWithValues: headers.map { ($0, row[$0, String.self] ?? "") })
        }
    }

    private func report(_ service: any CollectionCSVExporting) async throws -> Data {
        try await service.collectionCSV(at: now)
    }

    @Test func anEmptyCollectionHasOnlyAStableUTF8Header() async throws {
        let store = try AppDatabase()
        let data = try await report(store)
        #expect(data == Data((headers.joined(separator: ",") + "\r\n").utf8))
    }

    // A comma in the same field could hide a failure to quote an embedded line break.
    // In particular, Swift treats CRLF as a single Character.
    @Test(arguments: [",", "\"", "\r", "\n", "\r\n"])
    func eachSpecialSequenceOnItsOwnRequiresQuoting(_ sequence: String) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Silver\(sequence)Marsh")
        _ = try await store.add(.fixture(), finish: .nonfoil, condition: .played, to: .deck(deck.id), quantity: 1)
        let bytes = try await report(store)
        let csv = try #require(String(data: bytes, encoding: .utf8))
        let escaped = sequence == "\"" ? "\"\"" : sequence
        #expect(csv.contains(",\"Silver\(escaped)Marsh\","))
        let rows = try read(bytes)
        #expect(rows.count == 1)
        #expect(rows.first?["location"] == deck.name)
        #expect(rows.first?["quantity"] == "1")
    }

    @Test func independentReaderPreservesUnicodeQuotesCommasAndEmbeddedLineBreaks() async throws {
        let store = try AppDatabase()
        let name = "Élan, the \"Lantern\"\nKeeper"
        let printing = CardPrinting.fixture(name: name, number: "0042★")
        let deck = try await store.createDeck(named: "Café, \"North\"\r\n夜")
        let copies = try await store.add(
            printing, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 3
        )
        let first = try #require(copies.first)
        _ = try await store.update(first.id, .commander(true))
        let before = try await store.copies(of: nil, includeDeleted: true)
        let bytes = try await report(store)
        let repeated = try await report(store)
        #expect(bytes == repeated)
        let csv = try #require(String(data: bytes, encoding: .utf8))
        #expect(csv.contains("\"Élan, the \"\"Lantern\"\"\nKeeper\""))
        #expect(csv.contains("\"Café, \"\"North\"\"\r\n夜\""))
        #expect(csv.hasSuffix("\r\n"))
        #expect(!csv.contains(first.id.uuidString))
        #expect(!csv.contains(first.sync.originDeviceID.uuidString))
        for copy in copies {
            #expect(!csv.lowercased().contains(copy.id.uuidString.lowercased()))
            #expect(!csv.lowercased().contains(copy.sync.originDeviceID.uuidString.lowercased()))
        }
        let records = try read(bytes)
        #expect(records.count == 2)
        for row in records {
            #expect(row["card"] == name)
            #expect(row["set"] == printing.setCode)
            #expect(row["set_name"] == printing.setName)
            #expect(row["collector_number"] == "0042★")
            #expect(row["finish"] == "foil")
            #expect(row["condition"] == "nearMint")
            #expect(row["scryfall_id"] == printing.id.uuidString.lowercased())
            #expect(row["location"] == deck.name)
            #expect(row["location_type"] == "deck")
            #expect(row["price_status"] == "missing")
            #expect(row["aud_status"] == "missing")
            #expect(row["price_timestamp"] == "")
        }
        let commanders = records.filter { $0["commander"] == "true" }
        let ordinary = records.filter { $0["commander"] == "false" }
        #expect(commanders.map { $0["quantity"] } == ["1"])
        #expect(ordinary.map { $0["quantity"] } == ["2"])
        let after = try await store.copies(of: nil, includeDeleted: true)
        #expect(after == before)
    }

    @Test func equalDeckNamesKeepSeparateGroupsWithoutExposingPrivateIdentifiers() async throws {
        let store = try AppDatabase()
        let empty = try await store.createDeck(named: "Acorn grove")
        let first = try await store.createDeck(named: "Autumn frost")
        let second = try await store.createDeck(named: first.name)
        let card = CardPrinting.fixture()
        for deck in [first, second] {
            _ = try await store.add(card, finish: .foil, condition: .played, to: .deck(deck.id), quantity: 1)
            _ = try await store.add(card, finish: .nonfoil, condition: .played, to: .deck(deck.id), quantity: 2)
        }
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let bytes = try await report(store)
        let repeated = try await report(store)
        #expect(bytes == repeated)
        let csv = try #require(String(data: bytes, encoding: .utf8))
        #expect(!csv.contains(empty.name))
        for deck in [empty, first, second] {
            #expect(!csv.lowercased().contains(deck.id.uuidString.lowercased()))
        }
        let rows = try read(bytes)
        #expect(rows.count == 5)
        let deckRows = rows.filter { $0["location_type"] == "deck" }
        #expect(deckRows.count == 4)
        #expect(deckRows.allSatisfy { $0["location"] == first.name })
        let groups = Dictionary(grouping: deckRows) { $0["deck_number"] ?? "" }
        #expect(Set(groups.keys) == ["1", "2"])
        for group in groups.values {
            #expect(group.map { $0["quantity"] ?? "" }.sorted() == ["1", "2"])
            #expect(Set(group.compactMap { $0["finish"] }) == ["foil", "nonfoil"])
        }
        let collection = rows.filter { $0["location_type"] == "collection" }
        #expect(collection.map { $0["deck_number"] ?? "missing" } == [""])
    }

    @Test func aRejectedMoveLeavesAllFiftyCopiesInTheExportedCollectionGroup() async throws {
        let services = try await ExampleCollection.open(arguments: [
            "-BowerkeepExampleCollection", "-BowerkeepRejectMove"
        ])
        let store = services.repository
        let initial = try await report(services.csv)
        let groups = try await store.groups(matching: .init())
        let river = try #require(groups.first { $0.printing.name == "River Gate" })
        let copies = try await store.copies(of: river.printing.id, includeDeleted: false)
        try #require(copies.count == 50)
        let copy = try #require(copies.first)
        let decks = try await store.decks(includeDeleted: false)
        let deck = try #require(decks.first { $0.name == "Morning mist" })
        await #expect(throws: DatabaseError.self) {
            try await store.update(copy.id, .move(.deck(deck.id)))
        }

        let exported = try await report(services.csv)
        #expect(exported == initial)
        let rows = try read(exported)
        let matches = rows.filter { $0["scryfall_id"] == river.printing.id.uuidString.lowercased() }
        #expect(matches.count == 1)
        #expect(matches.first?["quantity"] == "50")
        #expect(matches.first?["location_type"] == "collection")
        #expect(rows.compactMap { $0["quantity"].flatMap(Int.init) }.reduce(0, +) == 63)
        let retained = try await store.copies(of: river.printing.id, includeDeleted: false)
        #expect(retained == copies)
    }

    @Test func exportedCSVIsNeverARestoreSourceAndTheNextExportUsesTheRestoredCollection() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AppDatabase(url: directory.appending(path: "library.sqlite"), exportDirectory: directory)
        let card = CardPrinting.fixture(name: "Harvest Moon")
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        let snapshot = try await report(store)
        let backup = try await store.createBackup()
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let edited = try await report(store)
        #expect(edited != snapshot)

        for filename in ["Collection.csv", "Renamed.bowerkeep"] {
            let url = directory.appending(path: filename)
            try snapshot.write(to: url)
            await #expect(throws: (any Error).self) { try await store.inspect(url) }
            let untouched = try await report(store)
            #expect(untouched == edited)
        }
        let inspection = try await store.inspect(backup)
        #expect(inspection.copies == 2)
        try await store.restore(inspection)
        let restored = try await report(store)
        #expect(restored == snapshot)
        let rows = try read(restored)
        #expect(rows.map { $0["quantity"] } == ["2"])
    }

    @Test func renamingAndDeletingSameNameDecksRegroupsTheReleasedCommanderExactlyOnce() async throws {
        let store = try AppDatabase()
        let first = try await store.createDeck(named: "Autumn frost")
        let second = try await store.createDeck(named: first.name)
        let card = CardPrinting.fixture()
        for deck in [first, second] {
            let added = try await store.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 1)
            let copy = try #require(added.first)
            _ = try await store.update(copy.id, .commander(true))
        }
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let renamed = try await store.renameDeck(first, to: "North, sunrise")
        try await store.deleteDeck(second.id)
        let bytes = try await report(store)
        let rows = try read(bytes)
        #expect(rows.count == 2)
        let held = try #require(rows.first { $0["location_type"] == "deck" })
        #expect(held["location"] == renamed.name)
        #expect(held["deck_number"] == "1")
        #expect(held["quantity"] == "1")
        #expect(held["commander"] == "true")
        let returned = try #require(rows.first { $0["location_type"] == "collection" })
        #expect(returned["location"] == "Collection")
        #expect(returned["deck_number"] == "")
        #expect(returned["quantity"] == "2")
        #expect(returned["commander"] == "false")
        let active = try await store.copies(of: nil, includeDeleted: false)
        #expect(active.count == 3)
        #expect(rows.compactMap { $0["quantity"].flatMap(Int.init) }.reduce(0, +) == active.count)
    }

    @Test func groupedQuantitiesReconcileAcrossTenThousandCopiesMovesAndTombstones() async throws {
        let store = try AppDatabase()
        let first = CardPrinting.fixture()
        let other = CardPrinting.fixture(name: first.name, setCode: "ALT", number: "42")
        let deck = try await store.createDeck(named: "Collection")
        let many = try await store.add(first, finish: .foil, condition: .played, to: .collection, quantity: 9_997)
        let moved = try #require(many.first)
        _ = try await store.update(moved.id, .move(.deck(deck.id)))
        let removed = try #require(many.last)
        _ = try await store.update(removed.id, .delete)
        _ = try await store.add(first, finish: .foil, condition: .damaged, to: .collection, quantity: 1)
        _ = try await store.add(other, finish: .nonfoil, condition: .played, to: .collection, quantity: 2)
        let active = try await store.copies(of: nil, includeDeleted: false)
        let bytes = try await report(store)
        let rows = try read(bytes)
        #expect(rows.count == 4)
        let counts = rows.compactMap { $0["quantity"].flatMap(Int.init) }
        #expect(counts.sorted() == [1, 1, 2, 9_995])
        #expect(counts.reduce(0, +) == active.count)
        #expect(active.count == 9_999)
        let deckRows = rows.filter { $0["location_type"] == "deck" }
        #expect(deckRows.count == 1)
        #expect(deckRows.first?["location"] == "Collection")
        #expect(deckRows.first?["quantity"] == "1")
        let damaged = rows.filter { $0["condition"] == "damaged" }
        #expect(damaged.first?["quantity"] == "1")
        let otherRows = rows.filter { $0["scryfall_id"] == other.id.uuidString.lowercased() }
        #expect(otherRows.first?["quantity"] == "2")
        #expect(otherRows.first?["location_type"] == "collection")
        try await store.deleteDeck(deck.id)
        let updated = try await report(store)
        let regrouped = try read(updated)
        #expect(regrouped.count == 3)
        #expect(regrouped.allSatisfy { $0["location_type"] == "collection" })
        #expect(regrouped.compactMap { $0["quantity"].flatMap(Int.init) }.sorted() == [1, 2, 9_996])
    }

    @Test func pricesArePerCopyAndCarryFinishStatusSourcesAndUTCObservationTimes() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil, .etched])
        let yesterday = now.addingTimeInterval(-86_400)
        let source = "Fixture, market"
        try await store.cachePrintings([card], alias: nil, at: now, prices: [
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_333, retrievedAt: now, source: source),
            PriceRecord(printingID: card.id, finish: .etched, usdMinorUnits: 5, retrievedAt: yesterday, source: source),
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: nil, retrievedAt: now, source: source)
        ])
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1.5, effectiveAt: Date(timeIntervalSince1970: 1_704_153_600),
            retrievedAt: now, source: "Fixture rate"
        ))
        for finish in CardFinish.allCases {
            _ = try await store.add(card, finish: finish, condition: .played, to: .collection, quantity: 2)
        }
        let bytes = try await report(store)
        // Value can hide all three finishes. CSV still covers the entire collection.
        try await store.setValueThreshold(2_001)
        let aboveHighestPrice = try await report(store)
        #expect(aboveHighestPrice == bytes)
        let rows = try read(bytes)
        #expect(rows.count == 3)
        for row in rows {
            #expect(row["quantity"] == "2")
            #expect(row["price_source"] == source)
            #expect(row["rate_status"] == "current")
            #expect(row["rate_source"] == "Fixture rate")
            #expect(row["aud_per_usd"] == "1.5")
            #expect(row["rate_effective"] == "2024-01-02T00:00:00.000Z")
            #expect(row["rate_timestamp"] == "2024-01-02T12:00:00.125Z")
        }
        let foil = rows.first { $0["finish"] == "foil" }
        #expect(foil?["usd"] == "13.33")
        #expect(foil?["indicative_aud"] == "20.00")
        #expect(foil?["price_status"] == "current")
        #expect(foil?["aud_status"] == "current")
        #expect(foil?["price_timestamp"] == "2024-01-02T12:00:00.125Z")
        let etched = rows.first { $0["finish"] == "etched" }
        #expect(etched?["usd"] == "0.05")
        #expect(etched?["indicative_aud"] == "0.08")
        #expect(etched?["price_status"] == "stale")
        #expect(etched?["aud_status"] == "stale")
        #expect(etched?["price_timestamp"] == "2024-01-01T12:00:00.125Z")
        let ordinary = rows.first { $0["finish"] == "nonfoil" }
        #expect(ordinary?["usd"] == "")
        #expect(ordinary?["indicative_aud"] == "")
        #expect(ordinary?["price_status"] == "missing")
        #expect(ordinary?["aud_status"] == "missing")
        #expect(ordinary?["price_timestamp"] == "2024-01-02T12:00:00.125Z")
    }

    @Test func missingAndStaleRatesAreDistinctFromZeroAndConversionOverflow() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        try await store.cachePrintings([card], alias: nil, at: now, prices: [
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 0, retrievedAt: now, source: "Fixture"),
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: .max, retrievedAt: now, source: "Fixture")
        ])
        _ = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let original = try await report(store)
        let unconverted = try read(original)
        #expect(unconverted.count == 2)
        #expect(unconverted.allSatisfy { $0["indicative_aud"] == "" && $0["aud_status"] == "missing" })
        #expect(unconverted.allSatisfy { $0["rate_status"] == "missing" && $0["aud_per_usd"] == "" })
        let yesterday = now.addingTimeInterval(-86_400)
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 2, effectiveAt: yesterday, retrievedAt: yesterday, source: "Fixture"
        ))
        let bytes = try await report(store)
        let rows = try read(bytes)
        let zero = rows.first { $0["finish"] == "nonfoil" }
        #expect(zero?["usd"] == "0.00")
        #expect(zero?["indicative_aud"] == "0.00")
        #expect(zero?["price_status"] == "current")
        #expect(zero?["rate_status"] == "stale")
        #expect(zero?["aud_status"] == "stale")
        let overflow = rows.first { $0["finish"] == "foil" }
        #expect(overflow?["usd"] == "92233720368547758.07")
        #expect(overflow?["indicative_aud"] == "")
        #expect(overflow?["aud_status"] == "missing")
    }
}

extension CollectionCSVTests {
    @Test func scanHistoryDoesNotLeakIntoTheExportOrInflateQuantitiesAfterUndoAndMove() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Winter market")
        let session = ScanContext(id: UUID(), destination: .deck(deck.id), condition: .played, startedAt: now)
        let catalog = SessionCatalog()
        let card = catalog.glade
        func decision() -> ScanRecord {
            ScanRecord(
                id: UUID(), recordedAt: now, confidence: 0.95, candidates: [card.id, catalog.river.id],
                latencyMilliseconds: 20, reviewed: true, resolvingDeferred: false
            )
        }
        let kept = try await store.fileScan(card, finish: .foil, record: decision(), in: session)
        let undone = try await store.fileScan(card, finish: .foil, record: decision(), in: session)
        try await store.undoScan(undone, in: session.id)
        let unresolved = decision()
        try await store.deferScan(unresolved, in: session)
        try await store.endScan(session.id, at: now)
        _ = try await store.update(kept.id, .move(.collection))
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)

        let bytes = try await report(store)
        let rows = try read(bytes)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == 2)
        #expect(rows.count == 1)
        let group = try #require(rows.first)
        #expect(group["quantity"] == String(copies.count))
        #expect(group["location_type"] == "collection")
        #expect(group["finish"] == "foil")
        #expect(group["condition"] == "played")
        #expect(group["scryfall_id"] == card.id.uuidString.lowercased())
        let text = String(decoding: bytes, as: UTF8.self).lowercased()
        #expect(!text.contains(deck.name.lowercased()))
        for id in [session.id, kept.id, undone.id, unresolved.id, catalog.river.id, deck.id] {
            #expect(!text.contains(id.uuidString.lowercased()))
        }
    }
}
