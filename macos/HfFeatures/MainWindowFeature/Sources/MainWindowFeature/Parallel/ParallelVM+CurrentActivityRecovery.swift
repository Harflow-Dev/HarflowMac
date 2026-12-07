import Foundation
import HfRepository
import MonitorCore

extension ParallelVM {
    func updateActivityRecovery(_ frame: EventObservationFrame) {
        let wasPending = currentActivityRecovery.isPending(frame.taskID)
        if let origin = currentActivityRecovery.observe(frame),
           let id = ownerByMember[frame.taskID], conversationByID[id]?.current.taskID == frame.taskID,
           residentIDs.contains(id), leases[frame.taskID] != nil {
            windowAdoption.acceptCurrentMember(id: id, taskID: frame.taskID, scope: frame.scope)
            history.adoptCurrentMember(frame.taskID, conversationID: id, frame: frame)
            if origin.scope != frame.scope { refreshingRetainedIDs.remove(id) }
        }
        considerActivityRecovery(frame)
        if wasPending != currentActivityRecovery.isPending(frame.taskID) { publishColumns() }
    }

    func reconcileActivityRecovery() {
        currentActivityRecovery.retain(Set(ownerByMember.keys))
        for id in Set(activityRecoveryTasks.keys).union(currentActivityRecovery.pendingIDs) {
            guard let owner = ownerByMember[id], residentIDs.contains(owner),
                  conversationByID[owner]?.current.taskID == id,
                  let frame = observationFrames[id], runningRecoveryTask(id, frame: frame) else {
                cancelActivityRecovery(id)
                continue
            }
        }
        for conversation in conversationByID.values {
            if let frame = observationFrames[conversation.current.taskID] { considerActivityRecovery(frame) }
        }
    }

    private func runningRecoveryTask(_ id: String, frame: EventObservationFrame) -> Bool {
        guard let fresh = useCase.task(id), fresh.status.isRunning,
              WorkflowNodePresentation.merged(latestSnapshots[id], with: fresh).status.isRunning else { return false }
        return frame.logState != .settling && frame.logState != .final && frame.logState != .incomplete
    }

    private func considerActivityRecovery(_ frame: EventObservationFrame) {
        let taskID = frame.taskID
        guard currentActivityRecovery.isEligible(frame), didSubscribe,
              let id = ownerByMember[taskID], residentIDs.contains(id), leases[taskID] != nil,
              conversationByID[id]?.current.taskID == taskID, !refreshingRetainedIDs.contains(id),
              runningRecoveryTask(taskID, frame: frame), useCase.observation(for: taskID) == frame else { return }
        if let previous = completedInputs[id]?.members.first(where: { $0.task.taskID == taskID })?.observation,
           previous.scope != frame.scope { return }
        guard currentActivityRecovery.begin(frame) else { return }
        windowAdoption.requireCapacityReplacement(id: id)
        publishColumns()
        let generation = leaseGenerations[taskID]
        let capturedEpoch = epoch
        activityRecoveryTasks[taskID] = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { activityRecoveryTasks[taskID] = nil }
            guard didSubscribe, epoch == capturedEpoch, residentIDs.contains(id),
                  ownerByMember[taskID] == id, conversationByID[id]?.current.taskID == taskID,
                  leases[taskID] != nil, leaseGenerations[taskID] == generation,
                  currentActivityRecovery.pendingScope(taskID) == frame.scope,
                  useCase.observation(for: taskID).scope == frame.scope,
                  currentActivityRecovery.isEligible(useCase.observation(for: taskID)),
                  runningRecoveryTask(taskID, frame: useCase.observation(for: taskID)) else {
                currentActivityRecovery.cancel(taskID)
                publishColumns()
                return
            }
            if !useCase.requestObservation(.rebaseWindow, for: taskID, scope: frame.scope) {
                currentActivityRecovery.cancel(taskID)
                publishColumns()
            }
        }
    }

    func projectActivityRecovery(_ column: inout ParallelColumnModel, conversation: Conversation) {
        guard currentActivityRecovery.isPending(conversation.current.taskID) else { return }
        column.isLoading = true
        column.history = EventHistoryState(isLoading: true)
        column.cachedHistoryNotice = nil
        column.onAdoptWindow = nil
        column.liveStep = nil
        column.noToolCallsText = nil
    }

    func cancelActivityRecovery(_ taskID: String) {
        activityRecoveryTasks.removeValue(forKey: taskID)?.cancel()
        currentActivityRecovery.cancel(taskID)
    }

    func cancelActivityRecoveryTasks() {
        for id in Array(activityRecoveryTasks.keys) { cancelActivityRecovery(id) }
        for id in currentActivityRecovery.pendingIDs { currentActivityRecovery.cancel(id) }
    }

    func resetActivityRecovery() {
        cancelActivityRecoveryTasks()
        currentActivityRecovery.reset()
    }
}
