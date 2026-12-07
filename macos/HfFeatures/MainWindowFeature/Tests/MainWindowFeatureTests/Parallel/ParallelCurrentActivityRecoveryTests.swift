import Combine
import Foundation
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import Testing

@MainActor
extension ParallelVMTests {
    @Test func givenRunningCurrentMemberWithRebaseAvailable_whenCapacityFailureArrives_thenRequestsOneScopedRecovery() async {
        // given
        let harness = makeSUT()
        let member = task(id: "parallel-recover", status: "running")
        let subject = PassthroughSubject<[TimelineItem], Never>()
        let first = EventObservationFrame(taskID: member.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.tasksBox.value[member.taskID] = member
        harness.availabilityBox.value[member.taskID] = .available
        harness.itemSubjectsBox.value[member.taskID] = subject
        harness.observationBox.value[member.taskID] = first
        harness.sut.didAppear()
        harness.tasksSubject.send([member])
        await waitUntil { harness.sut.columns.first?.task.taskID == member.taskID && harness.sut.isPresentationSettled }
        #expect(harness.sut.columns.first?.task.taskID == member.taskID && harness.sut.isPresentationSettled)
        await waitUntil { harness.requestObservationCallsBox.value == [member.taskID] }
        #expect(harness.requestObservationCallsBox.value == [member.taskID])

        // when — duplicate failure delivery and a new window identity belong to one failure chain.
        subject.send(first.items)
        let replacement = EventObservationFrame(taskID: member.taskID,
            scope: EventObservationScope(sessionID: first.scope.sessionID, sourceID: first.scope.sourceID, windowID: UUID()),
            revision: 2,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.observationBox.value[member.taskID] = replacement
        harness.historySubjectsBox.value[member.taskID]?.send(.init())
        await waitUntil { harness.sut.observationFrames[member.taskID] == replacement && harness.sut.isPresentationSettled }
        #expect(harness.sut.observationFrames[member.taskID] == replacement && harness.sut.isPresentationSettled)

        // then
        verify(harness.useCase).requestObservation(.value(.rebaseWindow), for: .value(member.taskID), scope: .any).called(1)
        harness.sut.didDisappear()
    }

    @Test func givenAcceptedCurrentMemberRecovery_whenWindowIsLoading_thenColumnShowsLoadingUntilHealthyReplacement() async {
        // given
        let harness = makeSUT()
        let member = task(id: "parallel-loading", status: "running")
        let subject = PassthroughSubject<[TimelineItem], Never>()
        let capacity = EventObservationFrame(taskID: member.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.tasksBox.value[member.taskID] = member
        harness.availabilityBox.value[member.taskID] = .available
        harness.itemSubjectsBox.value[member.taskID] = subject
        harness.observationBox.value[member.taskID] = capacity
        harness.sut.didAppear()
        harness.tasksSubject.send([member])
        await waitUntil { harness.sut.columns.first?.task.taskID == member.taskID && harness.sut.isPresentationSettled }
        #expect(harness.sut.columns.first?.task.taskID == member.taskID && harness.sut.isPresentationSettled)
        await waitUntil {
            harness.requestObservationCallsBox.value == [member.taskID]
                && harness.sut.columns.first?.isLoading == true && harness.sut.columns.first?.history.isLoading == true
        }
        #expect(harness.requestObservationCallsBox.value == [member.taskID])
        #expect(harness.sut.columns.first?.isLoading == true && harness.sut.columns.first?.history.isLoading == true)

        // A concurrent summary read can report a transient retryable failure for the old window.
        let transient = EventObservationFrame(taskID: member.taskID, scope: capacity.scope,
            revision: 2,
            history: .init(reasons: [.gaps], currentness: .reconnecting, availableActions: [.retryRead]))
        harness.observationBox.value[member.taskID] = transient
        subject.send(transient.items)
        await waitUntil { harness.sut.observationFrames[member.taskID] == transient && harness.sut.isPresentationSettled }
        #expect(harness.sut.columns.first?.isLoading == true)
        #expect(harness.sut.columns.first?.history.isLoading == true)
        #expect(harness.requestObservationCallsBox.value == [member.taskID])

        // when — the owner's replacement arrives with healthy current-source evidence.
        let healthy = EventObservationFrame(taskID: member.taskID,
            scope: EventObservationScope(sessionID: capacity.scope.sessionID, sourceID: capacity.scope.sourceID, windowID: UUID()),
            revision: 3, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        harness.observationBox.value[member.taskID] = healthy
        subject.send(healthy.items)

        // then
        await waitUntil { harness.sut.observationFrames[member.taskID] == healthy && harness.sut.columns.first?.history.isLoading == false }
        #expect(harness.sut.columns.first?.isLoading == false)
        #expect(harness.sut.columns.first?.onAdoptWindow == nil)
        verify(harness.useCase).requestObservation(.value(.rebaseWindow), for: .value(member.taskID), scope: .any).called(1)
        harness.sut.didDisappear()
    }

    @Test func givenAcceptedRecoveryGetsChangedWindowFailure_whenFrameArrives_thenLoadingEndsWithManualFallback() async {
        // given
        let harness = makeSUT()
        let member = task(id: "parallel-replacement-failed", status: "running")
        let subject = PassthroughSubject<[TimelineItem], Never>()
        let capacity = EventObservationFrame(taskID: member.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.tasksBox.value[member.taskID] = member
        harness.availabilityBox.value[member.taskID] = .available
        harness.itemSubjectsBox.value[member.taskID] = subject
        harness.observationBox.value[member.taskID] = capacity
        harness.sut.didAppear()
        harness.tasksSubject.send([member])
        await waitUntil {
            harness.requestObservationCallsBox.value == [member.taskID]
                && harness.sut.columns.first?.history.isLoading == true
        }

        // when — the attempt produces a changed window that still reports capacity.
        let failed = EventObservationFrame(taskID: member.taskID,
            scope: EventObservationScope(sessionID: capacity.scope.sessionID, sourceID: capacity.scope.sourceID, windowID: UUID()),
            revision: 2,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.observationBox.value[member.taskID] = failed
        subject.send(failed.items)

        // then
        await waitUntil { harness.sut.observationFrames[member.taskID] == failed && harness.sut.isPresentationSettled }
        #expect(harness.sut.columns.first?.isLoading == false)
        #expect(harness.sut.columns.first?.history.isLoading == false)
        #expect(harness.sut.columns.first?.onAdoptWindow != nil)
        #expect(harness.requestObservationCallsBox.value == [member.taskID])
        harness.sut.didDisappear()
    }

    @Test func givenMixedMembersWithOlderSourceAdoption_whenCurrentMemberNeedsRebase_thenOnlyCurrentMemberIsRequested() async {
        // given — the older execution needs explicit source adoption; only the running current turn is auto-recoverable.
        let harness = makeSUT()
        let older = task(id: "parallel-older", status: "completed", startedAt: Date(timeIntervalSince1970: 0))
        let current = task(id: "parallel-current", status: "running",
            startedAt: Date(timeIntervalSince1970: 1), parentTaskID: older.taskID)
        let olderSubject = PassthroughSubject<[TimelineItem], Never>()
        let currentSubject = PassthroughSubject<[TimelineItem], Never>()
        let olderSource = EventObservationFrame(taskID: older.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        let currentCapacity = EventObservationFrame(taskID: current.taskID,
            scope: EventObservationScope(sessionID: UUID(), sourceID: UUID(), windowID: UUID()), revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.tasksBox.value[older.taskID] = older
        harness.tasksBox.value[current.taskID] = current
        harness.availabilityBox.value[older.taskID] = .available
        harness.availabilityBox.value[current.taskID] = .available
        harness.itemSubjectsBox.value[older.taskID] = olderSubject
        harness.itemSubjectsBox.value[current.taskID] = currentSubject
        harness.observationBox.value[older.taskID] = olderSource
        harness.observationBox.value[current.taskID] = currentCapacity
        harness.sut.didAppear()
        harness.tasksSubject.send([older, current])

        // when
        await waitUntil { harness.sut.columns.first?.task.taskID == current.taskID && harness.sut.isPresentationSettled }
        #expect(harness.sut.columns.first?.task.taskID == current.taskID)
        #expect(harness.sut.isPresentationSettled)
        await waitUntil { harness.requestObservationCallsBox.value == [current.taskID] && harness.sut.columns.first?.isLoading == true }
        #expect(harness.requestObservationCallsBox.value == [current.taskID])
        #expect(harness.sut.columns.first?.isLoading == true)

        // A later source change on the older terminal member stays a separate, manual action.
        let changedOlder = EventObservationFrame(taskID: older.taskID,
            scope: EventObservationScope(sessionID: olderSource.scope.sessionID, sourceID: UUID(), windowID: UUID()), revision: 2,
            history: .init(reasons: [.unknownKind], currentness: .sourceChangePending, availableActions: [.adoptCurrentSource]))
        harness.observationBox.value[older.taskID] = changedOlder
        olderSubject.send(changedOlder.items)
        await waitUntil { harness.sut.observationFrames[older.taskID] == changedOlder }
        #expect(harness.sut.observationFrames[older.taskID] == changedOlder)
        let healthyCurrent = EventObservationFrame(taskID: current.taskID,
            scope: EventObservationScope(sessionID: currentCapacity.scope.sessionID, sourceID: currentCapacity.scope.sourceID, windowID: UUID()),
            revision: 2, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        harness.observationBox.value[current.taskID] = healthyCurrent
        currentSubject.send(healthyCurrent.items)
        await waitUntil {
            harness.sut.observationFrames[current.taskID] == healthyCurrent
                && harness.sut.columns.first?.isLoading == false
                && harness.sut.isPresentationSettled
        }
        #expect(harness.sut.observationFrames[current.taskID] == healthyCurrent)
        #expect(harness.sut.columns.first?.isLoading == false && harness.sut.isPresentationSettled)
        #expect(harness.sut.observationFrames[current.taskID] == healthyCurrent)
        #expect(harness.sut.columns.first?.isLoading == false)
        #expect(harness.sut.isPresentationSettled)

        // then
        #expect(harness.requestObservationCallsBox.value == [current.taskID])
        verify(harness.useCase).requestObservation(.any, for: .value(older.taskID), scope: .any).called(0)
        #expect(harness.sut.columns.first?.cachedHistoryNotice != nil)
        #expect(harness.sut.columns.first?.onAdoptWindow != nil)
        #expect(harness.sut.observationFrames[older.taskID]?.history.availableActions.contains(.adoptCurrentSource) == true)
        harness.sut.didDisappear()
    }

    @Test func givenCurrentMemberRecoveryIsRefused_whenCapacityFailureIsShown_thenColumnRetainsManualReplacement() async {
        // given
        let harness = makeSUT()
        harness.loadAdmissionBox.value = false
        let member = task(id: "parallel-refused", status: "running")
        let subject = PassthroughSubject<[TimelineItem], Never>()
        let capacity = EventObservationFrame(taskID: member.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.tasksBox.value[member.taskID] = member
        harness.availabilityBox.value[member.taskID] = .available
        harness.itemSubjectsBox.value[member.taskID] = subject
        harness.observationBox.value[member.taskID] = capacity
        harness.sut.didAppear()
        harness.tasksSubject.send([member])
        await waitUntil { harness.sut.columns.first?.task.taskID == member.taskID && harness.sut.isPresentationSettled }

        // when
        await waitUntil {
            harness.requestObservationCallsBox.value == [member.taskID]
                && harness.sut.columns.first?.isLoading == false && harness.sut.isPresentationSettled
        }

        // then
        verify(harness.useCase).requestObservation(.value(.rebaseWindow), for: .value(member.taskID), scope: .any).called(1)
        #expect(harness.sut.columns.first?.onAdoptWindow != nil)
        #expect(harness.sut.columns.first?.history.isLoading == false)
        harness.sut.didDisappear()
    }
}
