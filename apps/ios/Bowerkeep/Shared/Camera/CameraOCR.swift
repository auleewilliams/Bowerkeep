import AVFoundation
import ImageIO
import Vision

enum CameraOCRError: Error {
    case noFrame
    case invalidCrop
}

enum CameraOCR {
    static func live(_ pixels: CVPixelBuffer, viewfinder: Viewfinder, run: CameraRun) throws -> CameraText {
        // Video output already delivers upright portrait pixels.
        let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up, options: [:])
        return try text(handler, size: size, viewfinder: viewfinder, level: .fast, run: run)
    }

    static func still(_ photo: AVCapturePhoto, viewfinder: Viewfinder, run: CameraRun) throws -> CameraText {
        try StillRecognition.read(frame: {
            guard let image = photo.cgImageRepresentation() else { throw CameraOCRError.noFrame }
            return image
        }, cancelled: { run.cancelled }, recognize: { image in
            // The photo output expresses rotation as EXIF metadata, unlike the video output.
            let raw = photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber
            let orientation = raw.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) }
                ?? (image.width > image.height ? .right : .up)
            let rotated = [.right, .left, .rightMirrored, .leftMirrored].contains(orientation)
            let size = rotated
                ? CGSize(width: image.height, height: image.width)
                : CGSize(width: image.width, height: image.height)
            let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
            return try text(handler, size: size, viewfinder: viewfinder, level: .accurate, run: run)
        })
    }

    private static func text(
        _ handler: VNImageRequestHandler, size: CGSize, viewfinder: Viewfinder,
        level: VNRequestTextRecognitionLevel, run: CameraRun
    ) throws -> CameraText {
        guard let crop = viewfinder.crop(for: size) else { throw CameraOCRError.invalidCrop }
        func request(in region: CGRect) -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.regionOfInterest = region
            request.recognitionLevel = level
            request.recognitionLanguages = ["en-US"]
            // Unusual names, collector suffixes and set codes must survive as read.
            request.usesLanguageCorrection = false
            return request
        }
        let title = request(in: crop.title)
        let footer = request(in: crop.footer)
        let cancellation = VisionCancellation(requests: [title, footer])
        try run.withCancellation(onCancel: { cancellation.cancel() }) {
            try handler.perform([title, footer])
        }

        func lines(_ request: VNRecognizeTextRequest) -> [CameraText.Line] {
            (request.results ?? []).compactMap { observation in
                guard let first = observation.topCandidates(1).first else { return nil }
                return CameraText.Line(text: first.string, confidence: Double(first.confidence))
            }
        }
        return CameraText(title: lines(title), footer: lines(footer))
    }
}

/// Only VNRequest.cancel() crosses the queue boundary. Vision owns execution while
/// synchronous perform is active. Configuration and result reads stay on that thread.
private struct VisionCancellation: @unchecked Sendable {
    let requests: [VNRequest]

    func cancel() {
        requests.forEach { $0.cancel() }
    }
}

/// AVFoundation delivers the processing and completion callbacks in order for this single photo.
/// Keep only the extracted text until the final callback confirms the capture succeeded.
final class PhotoReader: NSObject, AVCapturePhotoCaptureDelegate {
    private let viewfinder: Viewfinder
    private let run: CameraRun
    private let completion: @Sendable (CameraText?) -> Void
    private var result: CameraText?

    init(viewfinder: Viewfinder, run: CameraRun, completion: @escaping @Sendable (CameraText?) -> Void) {
        self.viewfinder = viewfinder
        self.run = run
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?
    ) {
        guard error == nil, !run.cancelled else { return }
        result = autoreleasepool { try? CameraOCR.still(photo, viewfinder: viewfinder, run: run) }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        completion(error == nil && !run.cancelled ? result : nil)
        result = nil
    }
}
