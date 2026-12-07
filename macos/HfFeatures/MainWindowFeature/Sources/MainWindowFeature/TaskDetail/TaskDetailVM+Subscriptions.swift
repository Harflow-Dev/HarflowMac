//
//  TaskDetailVM+Subscriptions.swift
//  MainWindowFeature
//
//  The VM's Combine subscriptions and the per-member event leases, split out of `TaskDetailVM.swift`
//  to keep it under the lint limits (redesign phase 5). Behaviour is unchanged.
//

import Combine
import Foundation
import HfRepository
import MonitorCore

extension TaskDetailVM {
    func didAppear() {
        isMounted = true
        activateTopBar()
        seedHasListed()
        // Members (and so leases) come first: the repository only has a live stream for a leased
        // task, and a publisher requested before that is an empty one that never updates.
        recomputeMembersAndLeases()
        subscribeIfNeeded()
        loadConversationHistory(initial: true)
        evaluateChangesDemand()
    }

    /// Reads the listing's readiness synchronously when its publisher holds a current value, so the first pass of an
    /// appearance already knows a read listing and never shows the loading state for a task the listing does not hold.
    /// The subscription below keeps it current; a publisher with no current value leaves it unchanged. Written only
    /// when it changes.
    private func seedHasListed() {
        if let current = Self.currentValue(of: useCase.hasListedPublisher()), current != hasListed { hasListed = current }
    }

    /// The publisher's value at subscription time, `nil` when it holds none. Built outside the main actor because the
    /// publisher may be driven from another context.
    private nonisolated static func currentValue(of publisher: AnyPublisher<Bool, Never>) -> Bool? {
        var current: Bool?
        publisher.first()
.sink { current = $0 }
.cancel()
        return current
    }

    func subscribeIfNeeded() {
        guard !didSubscribe else { return }
        didSubscribe = true
        let epoch = timelineEpoch

        useCase.tasksPublisher()
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                recomputeMembersAndLeases()
            }
            .store(in: &cancellables)

        useCase.hasListedPublisher()
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] value in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                hasListed = value
                recompute()
            }
            .store(in: &cancellables)

        useCase.titlesPublisher()
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                recompute()
            }
            .store(in: &cancellables)

        useCase.snapshotsPublisher()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshots in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                // Plan review round 1, item 3: ignore a publication that doesn't touch any member of
                // THIS conversation — `snapshots` covers every task in the system, so it changes on
                // essentially every publish; a plain `.removeDuplicates()` on the whole dictionary
                // would almost never fire and buys nothing. Before membership is known at all
                // (`conversationMembers` still empty — e.g. a snapshot arriving ahead of the
                // listing), every publication still applies, so a real change is never dropped.
                // Duration drift on a running task with a start time is not a change (the snapshot
                // repository keeps it from publishing at all; this guard covers a dictionary that
                // changed through some other member).
                let touchesConversation = conversationMembers.isEmpty
                    || conversationMembers.contains { !latestSnapshots[$0.taskID].isEquivalent(to: snapshots[$0.taskID]) }
                guard touchesConversation else { return }
                latestSnapshots = snapshots
                recompute()
            }
            .store(in: &cancellables)

        subscribeToStopping(epoch: epoch)
        subscribeToStatusReads(epoch: epoch)

        useCase.busyPublisher()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] busy in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                latestBusy = busy
                recompute()
            }
            .store(in: &cancellables)

        useCase.outcomesPublisher()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] outcomes in
                guard let self, timelineEpoch == epoch, didSubscribe else { return }
                latestOutcomes = outcomes
                recompute()
            }
            .store(in: &cancellables)
    }

    func acquireSummaryMembers(_ ids: [String]) {
        memberLeaseAcquisition?.cancel()
        let missing = ids.filter { summaryLeases[$0] == nil }
        guard !missing.isEmpty else { return }
        let epoch = timelineEpoch
        memberLeaseAcquisition = Task { [weak self] in
            var count = 0
            var batchStart = ContinuousClock.now
            for id in missing {
                guard let self, !Task.isCancelled, timelineEpoch == epoch,
                      conversationMembers.contains(where: { $0.taskID == id }) else { return }
                if summaryLeases[id] == nil {
                    summaryLeases[id] = useCase.acquireSummaryLease(id)
                    summaryCancellables[id] = useCase.observationPublisher(for: id)
                        .receive(on: DispatchQueue.main)
.sink { [weak self] _ in
                            guard let self, timelineEpoch == epoch, summaryLeases[id] != nil else { return }
                            observationFrames[id] = useCase.observation(for: id)
                            recompute()
                        }
                }
                count += 1
                if count >= 4 || batchStart.duration(to: .now) >= .milliseconds(4) {
                    await Task.yield()
                    count = 0
                    batchStart = .now
                }
            }
        }
    }

    /// Two INDEPENDENT subscriptions, deliberately not a `CombineLatest` of the two publishers: a
    /// tailer can append new items with no availability change (and vice versa), and
    /// `CombineLatest` would otherwise wait for both to have emitted at least once before ever
    /// firing, silently dropping the first update whichever publisher fires alone.
    func acquireMemberLease(_ id: String) {
        guard leases[id] == nil else { return }
        let epoch = timelineEpoch
        let token = UUID()
        memberLeaseTokens[id] = token
        leases[id] = useCase.acquireEventLease(id)
        applyObservation(useCase.observation(for: id), for: id)
        let subscriptions = [useCase.observationPublisher(for: id)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frame in
                guard let self, timelineEpoch == epoch, memberLeaseTokens[id] == token,
                      useCase.observation(for: id) == frame else { return }
                applyObservation(frame, for: id)
                recompute()
            }]
        memberCancellables[id] = subscriptions
    }

    func applyObservation(_ frame: EventObservationFrame, for id: String) {
        if id == currentTaskID, frame.taskID != id || !frame.qualifiesForSettlingNotice { settlingReadEvidence = nil }
        observationFrames[id] = frame
        itemsByMember[id] = frame.items
        eventsByMember[id] = frame.events
        eventsAvailabilityByMember[id] = frame.presentationAvailability
        updateActivityRecovery(frame)
    }

    func releaseMemberLease(_ id: String) {
        cancelActivityRecovery(id)
        if id == currentTaskID { settlingReadEvidence = nil }
        leases[id]?.release()
        leases[id] = nil
        memberLeaseTokens[id] = nil
        memberCancellables[id] = nil
        eventsByMember[id] = nil
        itemsByMember[id] = nil
        eventsAvailabilityByMember[id] = nil
    }
}
