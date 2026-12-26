import Foundation
import Observation

@MainActor @Observable
final class SettingsModel {
    private let edits: LibraryEdits
    private let preferences: any SettingsRepository
    @ObservationIgnored private var conditionRequest = UUID()
    private(set) var defaultCondition: CardCondition = .nearMint
    let confidenceGate = PrintingResolver.confidenceGate

    private let thresholdChanged: @MainActor (Int64) -> Void
    @ObservationIgnored private var thresholdRequest = UUID()
    private(set) var threshold = ValueThreshold.defaultCents
    private(set) var thresholdUnavailable = false

    init(
        preferences: any SettingsRepository, edits: LibraryEdits = LibraryEdits(),
        thresholdChanged: @escaping @MainActor (Int64) -> Void = { _ in }
    ) {
        self.edits = edits
        self.preferences = preferences
        self.thresholdChanged = thresholdChanged
    }

    func loadThreshold() async throws {
        let request = UUID()
        thresholdRequest = request
        do {
            let saved = try await preferences.valueThreshold()
            guard thresholdRequest == request else { return }
            publish(saved)
        } catch {
            if thresholdRequest == request { thresholdUnavailable = true }
            throw error
        }
    }

    func saveThreshold(_ amount: String) async throws {
        guard let cents = ValueThreshold.parse(amount) else { throw ValueThreshold.Error.invalidAmount }
        let request = UUID()
        thresholdRequest = request
        try await edits.write { try await preferences.setValueThreshold(cents) }
        guard thresholdRequest == request else { return }
        publish(cents)
    }

    private func publish(_ cents: Int64) {
        threshold = cents
        thresholdUnavailable = false
        thresholdChanged(cents)
    }

    func load() async throws {
        let request = UUID()
        conditionRequest = request
        let condition = try await preferences.defaultCondition()
        guard conditionRequest == request else { return }
        defaultCondition = condition
    }

    func setDefaultCondition(_ condition: CardCondition) async throws {
        let request = UUID()
        conditionRequest = request
        try await edits.write { try await preferences.setDefaultCondition(condition) }
        guard conditionRequest == request else { return }
        defaultCondition = condition
    }
}
