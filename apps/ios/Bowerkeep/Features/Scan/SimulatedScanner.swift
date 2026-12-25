#if DEBUG
import AVFoundation
import Foundation

extension ScanCameraModel {
    static func simulator(arguments: [String], session: ScanSessionModel) -> ScanCameraModel {
        let access: CameraAccess = arguments.contains("-BowerkeepCameraDenied") ? .denied : .authorized
        let scanner = SimulatedScanner(longReadout: arguments.contains("-BowerkeepLongReadout"))
        return ScanCameraModel(permission: SimulatedAuthorization(access: access), camera: scanner) {
            [weak session] id, evidence, trigger in
            Task { await session?.accept(evidence, captureID: id, trigger: trigger) }
        }
    }
}

/// The simulator never opens a camera or synthesizes a photo. It supplies text at the same
/// boundary as the device OCR callback. These types and launch arguments are absent in Release.
struct SimulatedAuthorization: CameraAuthorizing {
    let access: CameraAccess
    func currentAccess() async -> CameraAccess { access }
    func requestAccess() async -> CameraAccess { access }
}

@MainActor
final class SimulatedScanner: CameraSource {
    let previewLayer: AVCaptureVideoPreviewLayer? = nil
    private var receive: CameraEventHandler?
    private let longReadout: Bool
    private var step = 0

    init(longReadout: Bool = false) { self.longReadout = longReadout }

    func start(_ handler: @escaping CameraEventHandler) {
        receive = handler
        handler(.ready)
    }

    func update(_ viewfinder: Viewfinder) {
        if viewfinder.crop(for: viewfinder.preview) != nil { receive?(.ready) }
    }

    func shutter() {
        guard let receive else { return }
        receive(.capturing)
        if longReadout {
            receive(.recognized(CameraText(
                title: [.init(text: "Mist Beyond the Long River", confidence: 0.96)],
                footer: [.init(text: "R 12345a", confidence: 0.95), .init(text: "ABCDE • EN", confidence: 0.98)]
            )))
            return
        }
        // This cursor survives a sheet dismissal just like a stack of physical cards.
        let reading: CameraText
        switch step {
        case 1:
            reading = CameraText(
                title: [.init(text: "Green Glade", confidence: 0.97)],
                footer: [.init(text: "R 0091", confidence: 0.96), .init(text: "TST • EN", confidence: 0.98)]
            )
        case 2:
            reading = CameraText(title: [.init(text: "Frost Harbour", confidence: 0.92)], footer: [])
        default:
            reading = CameraText(
                title: [.init(text: "River Gate", confidence: 0.96)],
                footer: [.init(text: "R 0042", confidence: 0.95), .init(text: "TST • EN", confidence: 0.98)]
            )
        }
        step = (step + 1) % 3
        receive(.recognized(reading))
    }

    func stop() { receive = nil }
}

struct SimulatedCatalog: PrintingCatalog {
    let printing = CardPrinting(
        id: UUID(), oracleID: UUID(), name: "River Gate", setCode: "TST", setName: "Test Edition",
        collectorNumber: "42", language: "en", typeLine: "Land", finishes: [.nonfoil], imageURL: nil
    )
    let glade = CardPrinting(
        id: UUID(), oracleID: UUID(), name: "Green Glade", setCode: "TST", setName: "Test Edition",
        collectorNumber: "91", language: "en", typeLine: "Land", finishes: [.nonfoil, .foil, .etched], imageURL: nil
    )
    private let long = CardPrinting(
        id: UUID(), oracleID: UUID(), name: "Mist Beyond the Long River", setCode: "ABCDE", setName: "River Tales",
        collectorNumber: "12345a", language: "en", typeLine: "Land", finishes: [.nonfoil], imageURL: nil
    )
    private let harbour: [CardPrinting] = {
        let oracle = UUID()
        return [
            ("MST", "Mists of Winter", "12", 2026, "2015"),
            ("WTR", "Winter Light", "36", 2008, "2003"),
            ("SEA", "The Quiet Sea", "54", 1998, "1997"),
            ("ASH", "Ash and Snow", "108", 1996, "1993")
        ].map { code, set, number, year, frame in
            CardPrinting(
                id: UUID(), oracleID: oracle, name: "Frost Harbour", setCode: code, setName: set,
                collectorNumber: number, language: "en", typeLine: "Land", finishes: [.nonfoil], imageURL: nil,
                releaseYear: year, frame: frame
            )
        }
    }()

    private let competing = CardPrinting(
        id: UUID(), oracleID: UUID(), name: "River Gate", setCode: "TST", setName: "Test Edition",
        collectorNumber: "42", language: "en", typeLine: "Land", finishes: [.etched], imageURL: nil
    )
    private let includeCompeting: Bool

    init(includeCompeting: Bool = false) { self.includeCompeting = includeCompeting }

    var cards: [CardPrinting] { [printing, glade, long] + harbour + (includeCompeting ? [competing] : []) }

    func fuzzy(name: String) async throws -> CatalogResult {
        let matches = cards.filter { $0.name.localizedCaseInsensitiveContains(name) }
        return CatalogResult(printings: Array(matches.prefix(3)), isStale: false)
    }

    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult {
        let matches = cards.filter { $0.setCode == setCode.uppercased() && $0.collectorNumber == collectorNumber }
        return CatalogResult(printings: matches, isStale: false)
    }

    func batch(ids: [UUID]) async throws -> CatalogResult {
        CatalogResult(printings: cards.filter { ids.contains($0.id) }, isStale: false)
    }

    func allPrintings(of printing: CardPrinting) async throws -> CatalogResult {
        CatalogResult(printings: cards.filter { $0.oracleID == printing.oracleID }, isStale: false)
    }
}

enum ExampleCollection {
    private struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            throw URLError(.notConnectedToInternet)
        }
    }

    static func open(arguments: [String]) async throws -> AppServices {
        let store = try AppDatabase()
        let catalog = SimulatedCatalog(includeCompeting: arguments.contains("-BowerkeepCompetingScans"))
        let now = Date.now
        let quotes = CardFinish.allCases.map { finish in
            PriceRecord(
                printingID: catalog.glade.id, finish: finish,
                usdMinorUnits: finish == .etched ? nil : (finish == .foil ? 1_600 : 300),
                retrievedAt: now, source: "Sample market"
            )
        }
        try await store.cachePrintings(catalog.cards, alias: nil, at: now, prices: quotes)
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1.5, effectiveAt: now, retrievedAt: now, source: "Sample"
        ))
        if arguments.contains("-BowerkeepExampleDeck") {
            _ = try await store.createDeck(named: "Morning mist")
        }
        if arguments.contains("-BowerkeepCompetingDecks") {
            for name in ["Collection", "Morning mist", "Morning mist"] {
                _ = try await store.createDeck(named: name)
            }
        }
        return AppServices(database: store, cards: Offline(), rates: Offline(), isExpensive: { true }, catalog: catalog)
    }
}
#endif
