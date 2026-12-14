import Foundation

/// Pauses between frames without discarding decoder position, object IDs, or
/// tracker history. Cancellation still interrupts a paused task.
actor PrivacyAnalysisControl {
    private var paused = false

    func setPaused(_ value: Bool) { paused = value }

    func checkpoint() async throws {
        while paused { try await Task.sleep(for: .milliseconds(120)) }
        try Task.checkCancellation()
    }
}
