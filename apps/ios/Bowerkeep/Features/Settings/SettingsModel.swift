import Foundation
import Observation

@MainActor @Observable
final class SettingsModel {
    private let preferences: any SettingsRepository
    @ObservationIgnored private var conditionRequest = UUID()
    private(set) var defaultCondition: CardCondition = .nearMint
    let confidenceGate = PrintingResolver.confidenceGate

    init(preferences: any SettingsRepository) {
        self.preferences = preferences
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
        try await preferences.setDefaultCondition(condition)
        guard conditionRequest == request else { return }
        defaultCondition = condition
    }
}
