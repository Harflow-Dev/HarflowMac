import Foundation
import HfRepository

// MARK: - CurrentActivityRecovery

/// One automatic replacement per qualified source failure chain. Window replacement is not retirement.
@MainActor
final class CurrentActivityRecovery {
    private struct Source: Hashable {
        let taskID: String
        let sessionID: UUID
        let sourceID: UUID

        init(_ frame: EventObservationFrame) {
            self.taskID = frame.taskID
            self.sessionID = frame.scope.sessionID
            self.sourceID = frame.scope.sourceID
        }
    }

    struct Origin {
        let scope: EventObservationScope
        let revision: Int

        init(_ frame: EventObservationFrame) {
            self.scope = frame.scope
            self.revision = frame.revision
        }

        func matchesSource(_ frame: EventObservationFrame) -> Bool {
            scope.sessionID == frame.scope.sessionID && scope.sourceID == frame.scope.sourceID
        }
    }

    private var attempted: [Source: Origin] = [:]
    private var pending: [String: Origin] = [:]

    func begin(_ frame: EventObservationFrame) -> Bool {
        guard isEligible(frame), attempted[Source(frame)] == nil, pending[frame.taskID] == nil else { return false }
        attempted[Source(frame)] = Origin(frame)
        pending[frame.taskID] = Origin(frame)
        return true
    }

    func isEligible(_ frame: EventObservationFrame) -> Bool {
        frame.history.currentness == .current && !frame.history.isLoading
            && frame.history.reasons.contains(.capacity) && frame.history.availableActions.contains(.rebaseWindow)
            && !frame.history.availableActions.contains(.adoptCurrentSource)
    }

    /// Returns the completed replacement's origin, only for a changed window from the same source.
    func observe(_ frame: EventObservationFrame) -> Origin? {
        let source = Source(frame)
        if frame.history.currentness == .current {
            attempted = attempted.filter { $0.key.taskID != frame.taskID || $0.key == source }
        }
        let activeReplacement = pending[frame.taskID].map {
            $0.matchesSource(frame) && $0.scope.windowID != frame.scope.windowID
        } ?? false
        let origin = attempted[source]
        let replaced = origin.map {
            $0.scope.windowID != frame.scope.windowID && frame.revision > $0.revision
        } ?? false
        let succeeded = frame.history.currentness == .current && !frame.history.isLoading
            && frame.history.failure == nil && !frame.history.availableActions.contains(.rebaseWindow)
            && !frame.history.availableActions.contains(.adoptCurrentSource)
            && frame.history.reasons.isDisjoint(with: [.capacity, .nonprogress, .unavailable, .captureUnavailable, .requestUnavailable, .resetExhausted])
        let healthy = succeeded && frame.history.caughtUp && frame.history.forwardDrained
        if let current = pending[frame.taskID] {
            let stopped = frame.history.currentness == .reconnecting
                && frame.history.availableActions.isEmpty && !frame.history.isLoading
            if !current.matchesSource(frame) || frame.history.currentness == .sourceChangePending || stopped {
                pending[frame.taskID] = nil
            } else if frame.scope.windowID != current.scope.windowID, !frame.history.isLoading {
                pending[frame.taskID] = nil
            }
        }
        if replaced, healthy { attempted[source] = nil }
        return activeReplacement && replaced && succeeded ? origin : nil
    }

    func pendingScope(_ taskID: String) -> EventObservationScope? { pending[taskID]?.scope }
    func isPending(_ taskID: String) -> Bool { pending[taskID] != nil }
    var pendingIDs: Set<String> { Set(pending.keys) }
    func cancel(_ taskID: String) { pending[taskID] = nil }

    func retain(_ taskIDs: Set<String>) {
        attempted = attempted.filter { taskIDs.contains($0.key.taskID) }
        pending = pending.filter { taskIDs.contains($0.key) }
    }

    func reset() {
        attempted.removeAll()
        pending.removeAll()
    }
}
