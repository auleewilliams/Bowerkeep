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

enum ScanTrigger: Sendable {
    case automatic, shutter

    /// An automatic capture was triggered by its live reading. A shutter tap
    /// can catch a new card before the next live frame, even on the first scan.
    func keepsLiveReading(_ live: CardEvidence.Footer?, for still: CardEvidence.Footer?) -> Bool {
        guard self == .shutter, let still else { return true }
        return live == still
    }
}

/// Decides when to take a still. Only the later recognition step can establish a printing.
struct CaptureGate {
    private struct Delivered {
        var titles = Set<String>()
        var liveFooter: CardEvidence.Footer?
        var stillFooter: CardEvidence.Footer?

        func permitsChange(to footer: CardEvidence.Footer?) -> Bool {
            guard let stillFooter, let footer else { return false }
            return footer != stillFooter && footer != liveFooter
        }
    }

    private var previous = ""
    private var previousFooter: CardEvidence.Footer?
    private var streak = 0
    private var lastRevision: UInt64 = 0
    private var delivered = Delivered()
    private var trigger: ScanTrigger?
    var isCapturing: Bool { trigger != nil }

    mutating func observe(
        _ frame: CameraText, focusStable: Bool, exposureStable: Bool, revision: UInt64 = 0
    ) -> Bool {
        observe(
            frame.singleTitle?.text ?? "", focusStable: focusStable,
            exposureStable: exposureStable, revision: revision, footer: frame.evidence.reliableFooter
        )
    }

    mutating func observe(
        _ title: String, focusStable: Bool, exposureStable: Bool, revision: UInt64 = 0,
        footer: CardEvidence.Footer? = nil
    ) -> Bool {
        guard !isCapturing else { return false }
        if revision != lastRevision {
            lastRevision = revision
            streak = 0
        }
        let key = Self.key(title)
        let held = delivered.titles.contains(key)
        defer {
            previous = key
            previousFooter = footer
        }
        guard focusStable, exposureStable, !key.isEmpty, !held || delivered.permitsChange(to: footer) else {
            streak = 0
            return false
        }
        // A changed footer on a held title must agree across all three frames.
        // New titles can still trigger recognition for cards without a footer.
        let matchesPrevious = key == previous && (!held || footer == previousFooter)
        streak = matchesPrevious ? streak + 1 : 1
        guard streak == 3 else { return false }
        return begin(.automatic)
    }

    mutating func manual() -> Bool {
        begin(.shutter)
    }

    private mutating func begin(_ trigger: ScanTrigger) -> Bool {
        guard !isCapturing else { return false }
        self.trigger = trigger
        streak = 0
        return true
    }

    mutating func finish(still: CameraText?) {
        finish(title: still?.singleTitle?.text, footer: still?.evidence.reliableFooter)
    }

    /// Holding a card still must not add it twice. The shutter can capture another identical copy.
    mutating func finish(title: String? = nil, footer: CardEvidence.Footer? = nil) {
        // Commit only after delivery. A still cancelled by another card’s review
        // must remain eligible without forgetting the last delivered card.
        guard let trigger else { return }
        if trigger.keepsLiveReading(previousFooter, for: footer) {
            delivered = Delivered(titles: [previous], liveFooter: previousFooter, stillFooter: footer)
        } else {
            delivered = Delivered(stillFooter: footer)
        }
        // Fast live OCR can keep returning the same typo after accurate OCR corrected it.
        // Suppress both readings until a new capture replaces this pair.
        if let title {
            let key = Self.key(title)
            if !key.isEmpty { delivered.titles.insert(key) }
        }
        self.trigger = nil
    }

    mutating func reset() {
        self = CaptureGate()
    }

    /// Rebuilding the preview after a decision sheet must not photograph the same
    /// card again. Require three new frames for a changed card, or a manual tap.
    mutating func suspend() {
        let held = delivered
        reset()
        delivered = held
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
