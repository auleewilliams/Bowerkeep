import Foundation
import Observation

/// Shared by one set of tabs. A backup can contain the very same IDs and
/// revisions, so normal optimistic concurrency cannot identify a retired tab.
@MainActor @Observable
final class LibraryEdits {
    private var inFlight = 0
    private(set) var writesBlocked = false
    var canReplace: Bool { inFlight == 0 && !writesBlocked }

    func write<Result: Sendable>(_ operation: @MainActor () async throws -> Result) async throws -> Result {
        guard !writesBlocked else { throw CancellationError() }
        inFlight += 1
        defer { inFlight -= 1 }
        return try await operation()
    }

    func replacing(_ restore: @MainActor () async -> Bool) async -> Bool {
        guard canReplace else { return false }
        writesBlocked = true
        let restored = await restore()
        // Only a failed replacement can reuse this collection's edit controls.
        if !restored { writesBlocked = false }
        return restored
    }
}
