import Observation

@MainActor @Observable
final class SettingsModel {
    private let preferences: any SettingsRepository
    private(set) var defaultCondition: CardCondition = .nearMint
    let confidenceGate = 0.85

    init(preferences: any SettingsRepository) {
        self.preferences = preferences
    }

    func load() async throws {
        defaultCondition = try await preferences.defaultCondition()
    }

    func setDefaultCondition(_ condition: CardCondition) async throws {
        try await preferences.setDefaultCondition(condition)
        defaultCondition = condition
    }
}
