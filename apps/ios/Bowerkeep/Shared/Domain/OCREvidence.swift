/// A single Vision observation. Keep the original text and confidence in memory for review.
/// No camera buffer or image reference can enter these types.
struct OCRLine: Equatable, Sendable {
    enum Region: Sendable { case title, footer }
    enum Face: Sendable { case front, back }

    let region: Region
    let text: String
    let confidence: Double
    let face: Face

    init(_ region: Region, _ text: String, confidence: Double, face: Face = .front) {
        self.region = region
        self.text = text
        self.confidence = confidence
        self.face = face
    }
}

struct OCRField<Value: Equatable & Sendable>: Equatable, Sendable {
    enum State: Sendable { case missing, observed, conflict }

    private(set) var state: State = .missing
    private(set) var value: Value?
    private(set) var sources: [OCRLine] = []
    private var uncertain = false

    var confidence: Double? {
        guard state == .observed else { return nil }
        return sources.map(\.confidence).min()
    }

    var needsReview: Bool { uncertain || state != .observed }

    mutating func flagUncertainty(from observations: [OCRLine]) {
        sources.append(contentsOf: observations)
        uncertain = true
    }

    mutating func record(_ reading: Value, from source: OCRLine, repaired: Bool = false) {
        sources.append(source)
        uncertain = uncertain || repaired
        switch state {
        case .missing:
            value = reading
            state = .observed
        case .observed where value != reading:
            value = nil
            state = .conflict
        case .observed, .conflict:
            break
        }
    }
}

struct CardEvidence: Equatable, Sendable {
    let face: OCRLine.Face
    var title = OCRField<String>()
    var setCode = OCRField<String>()
    var collectorNumber = OCRField<String>()
    var language = OCRField<String>()
    var copyrightYear = OCRField<Int>()
}
