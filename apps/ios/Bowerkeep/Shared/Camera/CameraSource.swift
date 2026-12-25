import AVFoundation
import Foundation
import Synchronization

struct Viewfinder: Sendable, Equatable {
    let guide: CGRect
    let preview: CGSize

    func crop(for image: CGSize) -> CardCrop? {
        CardCrop(guide: guide, preview: preview, image: image)
    }
}

struct CameraReadiness {
    private var running = false
    private(set) var viewfinder: Viewfinder?

    var canCapture: Bool { running && viewfinder != nil }

    mutating func started() { running = true }

    mutating func update(_ layout: Viewfinder) {
        viewfinder = layout.crop(for: layout.preview) == nil ? nil : layout
    }

    mutating func stop() {
        running = false
        viewfinder = nil
    }
}

struct CameraText: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let text: String
        let confidence: Double
    }

    let title: [Line]
    let footer: [Line]

    /// Never use one of several competing readings to trigger an automatic capture.
    var singleTitle: Line? { title.count == 1 ? title.first : nil }

    /// Keep the regions and individual confidence values from this frame together.
    var evidence: CardEvidence {
        let names = title.map { OCRLine(.title, $0.text, confidence: $0.confidence) }
        let details = footer.map { OCRLine(.footer, $0.text, confidence: $0.confidence) }
        return CardTextParser.parse(names + details)
    }
}

enum CameraEvent: Sendable {
    case ready
    case live(CameraText, stable: Bool)
    case capturing
    case recognized(CameraText)
    case unreadable
    case unavailable
}

typealias CameraEventHandler = @MainActor @Sendable (CameraEvent) -> Void

@MainActor
protocol CameraSource: AnyObject {
    var previewLayer: AVCaptureVideoPreviewLayer? { get }
    func start(_ handler: @escaping CameraEventHandler)
    func update(_ viewfinder: Viewfinder)
    func shutter()
    func stop()
}

struct DeviceAuthorization: CameraAuthorizing {
    static func isTestLaunch(_ environment: [String: String]) -> Bool {
        environment["BOWERKEEP_UI_TEST"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
    }

    func currentAccess() async -> CameraAccess {
        guard !Self.isTestLaunch(ProcessInfo.processInfo.environment),
              AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil else {
            return .unavailable
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .undetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unavailable
        }
    }

    func requestAccess() async -> CameraAccess {
        guard !Self.isTestLaunch(ProcessInfo.processInfo.environment) else { return .unavailable }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return await currentAccess()
    }
}

/// Stop invalidates callbacks immediately, even if the capture queue is inside Vision.
final class CameraRun: Sendable {
    private struct State: Sendable {
        var stopped = false
        var operations: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())
    private let handler: CameraEventHandler

    init(_ handler: @escaping CameraEventHandler) {
        self.handler = handler
    }

    var cancelled: Bool { state.withLock { $0.stopped } }

    func withCancellation<Value>(
        onCancel: @escaping @Sendable () -> Void, operation: () throws -> Value
    ) throws -> Value {
        let id = UUID()
        try state.withLock {
            guard !$0.stopped else { throw CancellationError() }
            $0.operations[id] = onCancel
        }
        defer { state.withLock { $0.operations[id] = nil } }
        let value = try operation()
        guard !cancelled else { throw CancellationError() }
        return value
    }

    func cancel(interrupted: Bool = false) {
        // Never call Vision while holding the lock. Completion unregisters its own handler.
        let callbacks: [@Sendable () -> Void]? = state.withLock {
            guard !$0.stopped else { return nil }
            $0.stopped = true
            let pending = Array($0.operations.values)
            $0.operations.removeAll()
            return pending
        }
        guard let callbacks else { return }
        callbacks.forEach { $0() }
        if interrupted {
            DispatchQueue.main.async { [handler] in handler(.unavailable) }
        }
    }

    func send(_ event: CameraEvent, onDelivery: (@MainActor @Sendable () -> Void)? = nil) {
        DispatchQueue.main.async { [self] in
            guard !cancelled else { return }
            // Enqueue the capture lock before the handler can pause the camera.
            onDelivery?()
            handler(event)
        }
    }
}
