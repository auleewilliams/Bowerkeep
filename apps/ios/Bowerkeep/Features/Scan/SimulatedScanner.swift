#if DEBUG
import AVFoundation
import Foundation

extension CameraFlow {
    @MainActor
    static func simulator(arguments: [String]) -> Self {
        let access: CameraAccess = arguments.contains("-BowerkeepCameraDenied") ? .denied : .authorized
        let scanner = SimulatedScanner(longReadout: arguments.contains("-BowerkeepLongReadout"))
        let model = ScanCameraModel(permission: SimulatedAuthorization(access: access), camera: scanner)
        return Self(model: model, catalog: SimulatedCatalog())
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
        let reading = CameraText(
            title: [.init(text: "River Gate", confidence: 0.96)],
            footer: [.init(text: "R 0042", confidence: 0.95), .init(text: "TST • EN", confidence: 0.98)]
        )
        receive(.recognized(reading))
    }

    func stop() { receive = nil }
}

struct SimulatedCatalog: CardCatalog {
    private let printing = CardPrinting(
        id: UUID(), oracleID: UUID(), name: "River Gate", setCode: "TST", setName: "Test Edition",
        collectorNumber: "42", language: "en", typeLine: "Land", finishes: [.nonfoil], imageURL: nil
    )

    func fuzzy(name: String) async throws -> CatalogResult {
        let match = printing.name.localizedCaseInsensitiveContains(name)
        return CatalogResult(printings: match ? [printing] : [], isStale: false)
    }

    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult {
        let match = printing.setCode == setCode.uppercased()
            && collectorNumber == printing.collectorNumber
        return CatalogResult(printings: match ? [printing] : [], isStale: false)
    }

    func batch(ids: [UUID]) async throws -> CatalogResult {
        CatalogResult(printings: ids.contains(printing.id) ? [printing] : [], isStale: false)
    }
}
#endif
