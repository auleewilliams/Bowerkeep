import Foundation

protocol CameraAuthorizing: Sendable {
    func currentAccess() async -> CameraAccess
    func requestAccess() async -> CameraAccess
}

enum CameraAccess: Sendable {
    case undetermined, authorized, denied, restricted, unavailable

    var canCapture: Bool { self == .authorized }

    static func resolve(using provider: any CameraAuthorizing) async -> CameraAccess {
        let access = await provider.currentAccess()
        guard access == .undetermined, !Task.isCancelled else { return access }
        return await provider.requestAccess()
    }
}

/// Decides when to take a still. Only the later recognition step can establish a printing.
struct CaptureGate {
    private var previous = ""
    private var streak = 0
    private var lastRevision: UInt64 = 0
    private var lastCaptureTitles = Set<String>()
    private(set) var isCapturing = false

    mutating func observe(
        _ frame: CameraText, focusStable: Bool, exposureStable: Bool, revision: UInt64 = 0
    ) -> Bool {
        observe(
            frame.singleTitle?.text ?? "", focusStable: focusStable,
            exposureStable: exposureStable, revision: revision
        )
    }

    mutating func observe(
        _ title: String, focusStable: Bool, exposureStable: Bool, revision: UInt64 = 0
    ) -> Bool {
        guard !isCapturing else { return false }
        if revision != lastRevision {
            lastRevision = revision
            streak = 0
        }
        let key = Self.key(title)
        guard focusStable, exposureStable, !key.isEmpty, !lastCaptureTitles.contains(key) else {
            previous = key
            streak = 0
            return false
        }
        streak = key == previous ? streak + 1 : 1
        previous = key
        guard streak == 3 else { return false }
        return manual()
    }

    mutating func manual() -> Bool {
        guard !isCapturing else { return false }
        isCapturing = true
        streak = 0
        return true
    }

    mutating func finish(still: CameraText?) {
        finish(title: still?.singleTitle?.text)
    }

    /// Holding a card still must not add it twice. The shutter can capture another identical copy.
    mutating func finish(title: String? = nil) {
        // Commit only after delivery. A still cancelled by another card’s review
        // must remain eligible without forgetting the last delivered card.
        lastCaptureTitles = [previous]
        // Fast live OCR can keep returning the same typo after accurate OCR corrected it.
        // Suppress both readings until a new capture replaces this pair.
        if let title {
            let key = Self.key(title)
            if !key.isEmpty { lastCaptureTitles.insert(key) }
        }
        isCapturing = false
    }

    mutating func reset() {
        self = CaptureGate()
    }

    /// Rebuilding the preview after a decision sheet must not photograph the same
    /// card again. Require three new frames for the next title, or a manual tap.
    mutating func suspend() {
        let held = lastCaptureTitles
        reset()
        lastCaptureTitles = held
    }

    static func key(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

/// The captured frame lives only on the synchronous recognition stack. Neither closure escapes.
/// The capture delegate returns text and confidence values to the UI after this scope ends.
enum StillRecognition {
    static func read<Frame, Result>(
        frame: () throws -> Frame, cancelled: () -> Bool, recognize: (Frame) throws -> Result
    ) throws -> Result {
        guard !cancelled() else { throw CancellationError() }
        let input = try frame()
        guard !cancelled() else { throw CancellationError() }
        let text = try recognize(input)
        guard !cancelled() else { throw CancellationError() }
        return text
    }
}
