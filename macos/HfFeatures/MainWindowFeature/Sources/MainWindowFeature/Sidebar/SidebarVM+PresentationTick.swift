import Combine
import Foundation
import HfRepository
import MonitorCore
import SwiftUI

// MARK: - Sidebar presentation tick (B2)

/// The sidebar's explicit presentation clock. Until this, the republished-but-equal task array was
/// the only thing refreshing time-derived presentation (Today/Earlier bucketing, finished-task
/// ages); with unchanged polls publishing nothing, a minute-aligned tick takes over that duty —
/// one shot to the next minute boundary, then repeating every 60 s, re-aligned on each show.
/// Running elapsed labels do not use this tick: they already tick via
/// `TimelineView(.periodic(by: 1))` + `TaskInfo.elapsed(now:)` from `startedAt`.
@MainActor
final class SidebarPresentationClock {
    /// Whether anyone can see the Monitor — gates the workflow poll's cadence (paused while the
    /// window is hidden, immediate refresh on show) and the minute-aligned presentation tick.
    let visibility: any MonitorVisibility
    /// The presentation clock seam: the minute-aligned tick runs through it, so tests fire the
    /// tick directly instead of waiting a real minute (never `NullScheduling`, which never fires).
    let scheduler: any Scheduling
    var oneShot: AnyCancellable?
    var repeating: AnyCancellable?
    /// Bumped on every stop, so a one-shot already queued on the main actor can tell it is stale.
    var generation = 0

    init(visibility: any MonitorVisibility, scheduler: any Scheduling) {
        self.visibility = visibility
        self.scheduler = scheduler
    }
}

extension SidebarVM {
    func clockProofBaseline(for input: SidebarPresentationInput, requestID: UInt64?, writes: Int) -> Int? {
        guard let requestID, requestID == currentSidebarClockRequestID, writes == presentationWrites,
              presentationWorker == nil, activePresentationInput == nil, pendingPresentationInput == nil,
              let lastAppliedDiagnosticInput, input.hasSameSources(as: lastAppliedDiagnosticInput)
        else { return nil }
        return writes
    }

    func schedulePresentation(
        _ input: SidebarPresentationInput, requestedStart: UInt64?, clockRequestID: UInt64?, proofWrites: Int?
    ) {
        pendingPresentationScheduledStart = MonitorMetrics.begin()
        pendingPresentationStart = requestedStart
        if let active = activePresentationInput {
            pendingPresentationInput = input
            pendingSidebarClockRequestID = clockRequestID
            if !input.hasSameSources(as: active) {
                presentationRevision += 1
                presentationWorker?.cancel()
            }
            return
        }
        startPresentation(input, clockRequestID: clockRequestID, proofWrites: proofWrites)
    }

    private func startPresentation(_ input: SidebarPresentationInput, clockRequestID: UInt64?, proofWrites: Int? = nil) {
        let revision = presentationRevision
        let epoch = presentationEpoch
        let latencyStart = pendingPresentationStart ?? MonitorMetrics.begin()
        pendingPresentationStart = nil
        let schedulingStart = pendingPresentationScheduledStart
        pendingPresentationScheduledStart = nil
        let transaction = nextPresentationTransaction
        nextPresentationTransaction = Transaction()
        activePresentationInput = input
        let build = presentationBuild
        let worker = Task.detached(priority: .utility) { () -> SidebarPresentationBuild? in
            MonitorMetrics.end(schedulingStart, stage: .sidebarScheduling, sidebarClockRequestID: clockRequestID)
            let buildStart = MonitorMetrics.begin()
            let background = buildStart != nil && Self.isBackgroundThread()
            let result = await build(input)
            MonitorMetrics.end(buildStart, stage: .sidebarBuild, backgroundThread: background, sidebarClockRequestID: clockRequestID)
            return result
        }
        presentationWorker = worker
        presentationCompletion = Task { [weak self] in
            let result = await worker.value
            guard let self else { return }
            var expectedClockWrites: Int?
            if let result, presentationEnabled, epoch == presentationEpoch, revision == presentationRevision {
                let canProveClock = !worker.isCancelled
                    && canProveClockApply(input, result: result, requestID: clockRequestID, writes: proofWrites)
                let allowedWrites = withTransaction(transaction) { applyPresentation(result, clockRequestID: clockRequestID) }
                if canProveClock, let proofWrites, let allowedWrites { expectedClockWrites = proofWrites + allowedWrites }
                if latencyStart != nil, epoch == presentationEpoch { lastAppliedDiagnosticInput = input }
                MonitorMetrics.end(latencyStart, stage: .sidebarUpdateLatency, sidebarClockRequestID: clockRequestID)
            }
            presentationWorker = nil
            presentationCompletion = nil
            activePresentationInput = nil
            if presentationEnabled, let pending = pendingPresentationInput {
                let pendingClockRequestID = pendingSidebarClockRequestID
                pendingPresentationInput = nil
                pendingSidebarClockRequestID = nil
                startPresentation(pending, clockRequestID: pendingClockRequestID)
            } else if presentationEnabled {
                continueVisibleHistoryLoading()
            }
            // Check again after the synchronous transaction and history continuation in case they
            // published other state or triggered another request.
            if let clockRequestID, clockRequestID == currentSidebarClockRequestID, let expectedClockWrites,
               expectedClockWrites == presentationWrites, taskHistoryLoadTask == nil, workflowHistoryLoadTask == nil {
                MonitorMetrics.end(latencyStart, stage: .sidebarClockOnly, sidebarClockRequestID: clockRequestID)
            }
        }
    }

    private func canProveClockApply(
        _ input: SidebarPresentationInput, result: SidebarPresentationBuild, requestID: UInt64?, writes: Int?
    ) -> Bool {
        guard let requestID, requestID == currentSidebarClockRequestID, writes == presentationWrites,
              clock.visibility.mainWindowVisible, isConnected == (latestListError == nil && latestHasListed),
              connectionLine == useCase.connectionLine,
              input.collapsed == result.collapsed, input.expanded == result.expanded, input.siblings == result.siblings,
              input.workflowReveal == result.remainingWorkflowReveal
        else { return false }
        return input.hasSameSources(as: presentationInput())
    }

    private nonisolated static func isBackgroundThread() -> Bool { !Thread.isMainThread }

    /// (Re)starts the minute-aligned presentation tick. Called on `didAppear()` and on each show —
    /// re-aligning to the next boundary means a window shown at :59 is not left waiting a full
    /// minute for its first tick.
    func restartPresentationTick() {
        stopPresentationTick()
        // The tick runs only while the window is visible; the visibility subscription restarts it
        // on show, and a hidden window needs no time-derived refresh at all.
        guard clock.visibility.mainWindowVisible else { return }
        let scheduler = clock.scheduler
        let delay = scheduler.minuteBoundaryDelay(after: scheduler.now())
        let generation = clock.generation
        clock.oneShot = scheduler.schedule(after: delay) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, clock.generation == generation else { return }
                clock.repeating = scheduler.scheduleRepeating(every: 60) { [weak self] in
                    Task { @MainActor [weak self] in self?.minuteTicked() }
                }
                minuteTicked()
            }
        }
    }

    func stopPresentationTick() {
        currentSidebarClockRequestID = nil
        lastAppliedDiagnosticInput = nil
        clock.generation += 1
        clock.oneShot?.cancel()
        clock.oneShot = nil
        clock.repeating?.cancel()
        clock.repeating = nil
    }

    /// One minute boundary passed: a plain recompute — the background builder reads the current
    /// clock, and the equality-guarded presentation setters suppress anything that did not change.
    func minuteTicked() {
        guard clock.visibility.mainWindowVisible else { return }
        recompute(clockRequestID: MonitorMetrics.beginSidebarClockRequest())
    }

    /// Reacts to later visibility changes (the current value is handled by `didAppear()` itself:
    /// tick + recompute): an immediate recompute on show, then a re-aligned tick — the hidden
    /// interval left the ages stale; hiding stops the tick.
    func subscribeToVisibility() {
        clock.visibility
.mainWindowVisiblePublisher()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                if visible {
                    recompute()
                    restartPresentationTick()
                } else {
                    stopPresentationTick()
                }
            }
            .store(in: &cancellables)
    }
}
