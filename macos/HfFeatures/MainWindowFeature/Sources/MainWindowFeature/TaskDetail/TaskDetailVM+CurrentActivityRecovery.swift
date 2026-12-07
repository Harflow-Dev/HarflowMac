import Foundation
import HfRepository

extension TaskDetailVM {
    func isRecoveringActivity(_ taskID: String) -> Bool { recoveringActivityIDs.contains(taskID) }

    func updateActivityRecovery(_ frame: EventObservationFrame) {
        _ = currentActivityRecovery.observe(frame)
        publishActivityRecovery()
        considerActivityRecovery(frame)
    }

    func reconcileActivityRecovery() {
        let members = Set(conversationMembers.map(\.taskID))
        currentActivityRecovery.retain(members)
        for id in Set(activityRecoveryTasks.keys).union(currentActivityRecovery.pendingIDs) where id != currentTaskID || !members.contains(id) {
            cancelActivityRecovery(id)
        }
        if useCase.detail(currentTaskID)?.status.isRunning != true { cancelActivityRecovery(currentTaskID) }
        if let frame = observationFrames[currentTaskID] { considerActivityRecovery(frame) }
        publishActivityRecovery()
    }

    private func considerActivityRecovery(_ frame: EventObservationFrame) {
        guard currentActivityRecovery.isEligible(frame), isMounted, didSubscribe, currentTaskID == frame.taskID,
              conversationMembers.last?.taskID == frame.taskID, leases[frame.taskID] != nil,
              useCase.detail(frame.taskID)?.status.isRunning == true,
              useCase.observation(for: frame.taskID) == frame,
              currentActivityRecovery.begin(frame) else { return }
        publishActivityRecovery()
        let epoch = timelineEpoch
        let token = memberLeaseTokens[frame.taskID]
        activityRecoveryTasks[frame.taskID] = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { activityRecoveryTasks[frame.taskID] = nil }
            guard isMounted, didSubscribe, timelineEpoch == epoch, currentTaskID == frame.taskID,
                  conversationMembers.last?.taskID == frame.taskID, leases[frame.taskID] != nil,
                  memberLeaseTokens[frame.taskID] == token,
                  currentActivityRecovery.pendingScope(frame.taskID) == frame.scope,
                  useCase.observation(for: frame.taskID).scope == frame.scope,
                  currentActivityRecovery.isEligible(useCase.observation(for: frame.taskID)),
                  useCase.detail(frame.taskID)?.status.isRunning == true else {
                currentActivityRecovery.cancel(frame.taskID)
                publishActivityRecovery()
                recompute()
                return
            }
            if !useCase.requestObservation(.rebaseWindow, for: frame.taskID, scope: frame.scope) {
                currentActivityRecovery.cancel(frame.taskID)
                publishActivityRecovery()
                recompute()
            }
        }
    }

    func cancelActivityRecovery(_ taskID: String) {
        activityRecoveryTasks.removeValue(forKey: taskID)?.cancel()
        currentActivityRecovery.cancel(taskID)
        publishActivityRecovery()
    }

    func resetActivityRecovery() {
        let wasRecovering = !recoveringActivityIDs.isEmpty
        for task in activityRecoveryTasks.values { task.cancel() }
        activityRecoveryTasks.removeAll()
        currentActivityRecovery.reset()
        publishActivityRecovery()
        if wasRecovering {
            let members = conversationMembers.filter { loadedActivityMembers.contains($0.taskID) }
            let history = activityHistory(members)
            if timelineModel.history != history { timelineModel.history = history }
        }
    }

    private func publishActivityRecovery() {
        let next = currentActivityRecovery.pendingIDs
        if recoveringActivityIDs != next { recoveringActivityIDs = next }
    }
}
