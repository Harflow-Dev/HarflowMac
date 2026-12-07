import Combine
import Foundation
import HfRepository
import MonitorCore

extension TaskDetailVM {
    var orderedHistoryFrames: [EventObservationFrame] {
        conversationMembers.filter { loadedActivityMembers.contains($0.taskID) && leases[$0.taskID] != nil }
            .compactMap { observationFrames[$0.taskID] }
    }

    func observeRequest(_ id: String) {
        guard requestTaskID != id else { return }
        requestTaskID = id
        copyFeedback = nil
        requestSubscriptions.removeAll()
        requestReadState = useCase.requestState(for: id)
        let epoch = timelineEpoch
        requestSubscriptions.append(useCase.requestPublisher(for: id).receive(on: DispatchQueue.main).sink { [weak self] state in
            guard let self, timelineEpoch == epoch, requestTaskID == id,
                  useCase.requestState(for: id) == state else { return }
            requestReadState = state
            if state == .notRequested { useCase.readRequest(for: id, maxBytes: 65536) }
        })
        useCase.readRequest(for: id, maxBytes: 65536)
    }

    func observeRecovery(_ id: String) {
        guard recoveryTaskID != id else { return }
        recoveryTaskID = id
        recoverySubscriptions.removeAll()
        recoveredTranscript = useCase.recoveredTranscript(for: id)
        let epoch = timelineEpoch
        recoverySubscriptions.append(useCase.recoveredTranscriptPublisher(for: id).receive(on: DispatchQueue.main).sink { [weak self] frame in
            guard let self, timelineEpoch == epoch, recoveryTaskID == id,
                  useCase.recoveredTranscript(for: id) == frame else { return }
            recoveredTranscript = frame
        })
    }

    func didReadRequest(maxBytes: Int) {
        guard let id = requestTaskID else { return }
        useCase.readRequest(for: id, maxBytes: min(131072, max(1, maxBytes)))
    }

    func didCopyObservationText(_ text: String) {
        copyFeedback = routing.copyToPasteboard(text) ? "Copied" : "Select the displayed text and use your system copy command to copy it."
    }

    func didRequestObservation(_ action: EventObservationAction, taskID: String) {
        guard !isRecoveringActivity(taskID), let frame = observationFrames[taskID] else { return }
        _ = useCase.requestObservation(action, for: taskID, scope: frame.scope)
    }
}

extension TaskDetailVM {
    /// Recomputes conversation membership (Design point 6) from `identityTaskID` — the conversation's
    /// own normalised identity, NOT the fixed `taskID` this VM was opened through (Codex review
    /// round 2, finding 2) — diffs it against the currently-leased member set — acquiring a lease
    /// for every newly-seen member and releasing one for every member that dropped out (retention) —
    /// then recomputes everything else. Called on `didAppear()` and every later listing change,
    /// since a follow-up (Continue) introduces a brand new member the VM must start tailing
    /// immediately.
    ///
    /// Retention while open (Review round 1, item 4): when `identityTaskID` itself no longer
    /// resolves (its own record was pruned), this falls back to the oldest still-present member
    /// remembered from the last successful resolution (`Lineage.oldestSurvivor(among:in:)`, via
    /// `useCase.oldestSurvivor(among:)` — Codex review round 1, finding 3's shared, deterministic
    /// rule) and re-resolves THROUGH it — so an open conversation whose first member ages out keeps
    /// showing as the live conversation it still is, via its surviving member, rather than
    /// reporting the whole thing as gone. Every successful resolution then re-derives
    /// `identityTaskID` from the resolved conversation's own first member, so this keeps tracking
    /// the SAME conversation the sidebar does, even when it was opened through a later member.
    func recomputeMembersAndLeases() {
        let resolvedMembers = useCase.conversationMembers(of: identityTaskID)
        let requested = resolvedMembers.first { $0.taskID == taskID }
        let isExecutionChild = !isWorkflowBuilder && Self.isWorkflowExecutionChild(requested)
        var members = isExecutionChild ? [requested].compactMap(\.self) : resolvedMembers
        if !isExecutionChild, members.isEmpty, let survivor = useCase.oldestSurvivor(among: Set(lastKnownMemberIDsOldestFirst)) {
            members = useCase.conversationMembers(of: survivor)
        }
        if !members.isEmpty {
            lastKnownMemberIDsOldestFirst = members.map(\.taskID)
            identityTaskID = members[0].taskID
        }
        conversationMembers = members
        if let newest = members.last { loadedActivityMembers.insert(newest.taskID) }
        let allIDs = Set(members.map(\.taskID))
        acquireSummaryMembers(members.map(\.taskID))
        for id in Set(summaryLeases.keys).subtracting(allIDs) {
            summaryLeases.removeValue(forKey: id)?.release()
            summaryCancellables[id] = nil
        }
        let newIDs = allIDs.intersection(loadedActivityMembers)
        let oldIDs = Set(leases.keys)
        for id in newIDs.subtracting(oldIDs) { acquireMemberLease(id) }
        for id in oldIDs.subtracting(newIDs) { releaseMemberLease(id) }
        recompute()
    }

}
