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

struct CameraText: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let text: String
        let confidence: Double
    }

    let title: [Line]
    let footer: [Line]

    /// Never use one of several competing readings to trigger an automatic capture.
    var singleTitle: Line? { title.count == 1 ? title.first : nil }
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
    func currentAccess() async -> CameraAccess {
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil else {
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
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return await currentAccess()
    }
}

/// Stop invalidates callbacks immediately, even if the capture queue is inside Vision.
final class CameraRun: Sendable {
    private let stopped = Mutex(false)
    private let handler: CameraEventHandler

    init(_ handler: @escaping CameraEventHandler) {
        self.handler = handler
    }

    var cancelled: Bool { stopped.withLock { $0 } }

    func cancel() {
        stopped.withLock { $0 = true }
    }

    func send(_ event: CameraEvent) {
        Task { @MainActor in
            guard !cancelled else { return }
            handler(event)
        }
    }
}
