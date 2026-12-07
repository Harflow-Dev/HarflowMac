import HfRepository

// MARK: - ParallelWindowAdoption

/// Retained reading windows require explicit replacement when reacquisition creates a new local scope.
@MainActor
final class ParallelWindowAdoption {
    private var awaitingReplacement: Set<String> = []
    private var accepted: [String: EventObservationScope] = [:]
    private var unavailableReplacement: Set<String> = []
    private var capacityReplacement: Set<String> = []
    private(set) var pending: Set<String> = []

    /// Classifies pending source changes over the whole conversation membership (`memberIDs`), including
    /// members whose history is not displayed. Scope comparison and capacity use the displayed members.
    /// A manual replacement completes once displayed members are settled and no hidden member frame still has a
    /// pending source change; completion records accepted scopes for hidden members that have frames.
    func needsAdoption(id: String, previous: ParallelColumnInput?, memberIDs: [String], frames: [String: EventObservationFrame]) -> Bool {
        guard let previous else { return false }
        let blocked = memberIDs.contains { taskID in
            guard let frame = frames[taskID] else { return false }
            return frame.history.currentness == .sourceChangePending && !frame.history.availableActions.contains(.adoptCurrentSource)
        }
        if blocked { unavailableReplacement.insert(id) } else { unavailableReplacement.remove(id) }
        let capacity = previous.members.contains { frames[$0.task.taskID]?.history.availableActions.contains(.rebaseWindow) == true }
        if capacity { capacityReplacement.insert(id) } else { capacityReplacement.remove(id) }
        let displayedIDs = Set(previous.members.map(\.task.taskID))
        let hiddenFrames = memberIDs.filter { !displayedIDs.contains($0) }.compactMap { frames[$0] }
        if awaitingReplacement.contains(id) {
            let current = previous.members.compactMap { frames[$0.task.taskID] }
            let displayedSettled = current.count == previous.members.count
                && current.allSatisfy { $0.history.currentness == .current && !$0.history.isLoading }
            if displayedSettled, !hiddenFrames.contains(where: { $0.history.currentness == .sourceChangePending }) {
                adopt(id: id, frames: frames, members: Set((current + hiddenFrames).map(\.taskID)))
            } else { return true }
        }
        let displayedChanged = previous.members.contains { member in
            guard let frame = frames[member.task.taskID], let old = member.observation?.scope else { return false }
            return frame.scope != (accepted[member.task.taskID] ?? old) || frame.history.currentness == .sourceChangePending
                || frame.history.availableActions.contains(.rebaseWindow)
        }
        let hiddenChanged = hiddenFrames.contains { $0.history.currentness == .sourceChangePending }
        let changed = displayedChanged || hiddenChanged
        if changed { pending.insert(id) }
        return pending.contains(id)
    }

    func adopt(id: String, frames: [String: EventObservationFrame], members: Set<String>) {
        for member in members { accepted[member] = frames[member]?.scope }
        pending.remove(id)
        awaitingReplacement.remove(id)
    }

    func requireCapacityReplacement(id: String) {
        pending.insert(id)
        capacityReplacement.insert(id)
    }

    func acceptCurrentMember(id: String, taskID: String, scope: EventObservationScope) {
        accepted[taskID] = scope
        pending.remove(id)
    }

    func willReplace(id: String) { awaitingReplacement.insert(id) }

    func prepareColumn(_ column: inout ParallelColumnModel, id: String, adopt: @escaping () -> Void) {
        guard pending.contains(id) else { return }
        column.cachedHistoryNotice = "Observation session changed · cached history is not current. Replace this window to load current activity."
        if capacityReplacement.contains(id) {
            column.cachedHistoryNotice = "This view's activity limit has been reached. "
                + "Retained rows and reading position are preserved until you replace this window."
        }
        if unavailableReplacement.contains(id) {
            column.cachedHistoryNotice = "Current activity is unavailable because this observation's recovery limit has been reached. "
                + "Cached history is not current."
            column.onAdoptWindow = nil
        } else { column.onAdoptWindow = adopt }
        column.liveStep = nil
        column.stepCountText = nil
        column.noToolCallsText = nil
        column.isLoading = false
        column.history = .init()
    }

    func reset() {
        awaitingReplacement.removeAll()
        accepted.removeAll()
        unavailableReplacement.removeAll()
        capacityReplacement.removeAll()
        pending.removeAll()
    }
}
