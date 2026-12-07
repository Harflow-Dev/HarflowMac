import Foundation
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import Testing

@MainActor
extension TaskDetailVMTests {
    @Test func givenRunningCurrentTaskWithRebaseAvailable_whenCapacityFailureArrives_thenRequestsOneScopedRecovery() async {
        // given
        let taskID = "recover-current"
        let fixtures = Fixtures()
        let running = task(id: taskID, status: "running")
        fixtures.detailBox.value = running
        let attempts = Box(0)
        fixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { attempts.value += 1 }
            return false
        }
        fixtures.statusReadProvider.value = { id in
            id == taskID ? TaskSnapshotReadOutcome(revision: 2, task: running) : nil
        }
        let first = EventObservationFrame(taskID: taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = first
        let harness = makeSUT(taskID: taskID, fixtures: fixtures)
        harness.sut.didAppear()
        harness.tasksSubject.send([running])
        await waitUntil { harness.sut.currentTaskID == taskID && harness.sut.observationFrames[taskID] == first && attempts.value == 1 }
        #expect(harness.sut.currentTaskID == taskID && harness.sut.observationFrames[taskID] == first)
        #expect(attempts.value == 1)

        // when — a duplicate failure and a replacement window belong to one failure chain.
        let duplicate = EventObservationFrame(taskID: taskID, scope: first.scope, revision: 2,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = duplicate
        harness.observationSubject.send(duplicate)
        await waitUntil { harness.sut.observationFrames[taskID] == duplicate }
        #expect(harness.sut.observationFrames[taskID] == duplicate)
        let replacement = EventObservationFrame(taskID: taskID,
            scope: EventObservationScope(sessionID: first.scope.sessionID, sourceID: first.scope.sourceID, windowID: UUID()),
            revision: 3,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = replacement
        harness.observationSubject.send(replacement)
        await waitUntil { harness.sut.observationFrames[taskID] == replacement }
        #expect(harness.sut.observationFrames[taskID] == replacement)

        // then
        #expect(attempts.value == 1)
        verify(harness.useCase).requestObservation(.value(.rebaseWindow), for: .value(taskID), scope: .any).called(1)
        harness.sut.didDisappear()
    }

    @Test func givenAutomaticRequestIsRefused_whenCapacityFailureIsShown_thenManualRebaseRemainsAvailable() async {
        // given
        let taskID = "refused-recovery"
        let fixtures = Fixtures()
        let running = task(id: taskID, status: "running")
        fixtures.detailBox.value = running
        let attempts = Box(0)
        fixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { attempts.value += 1 }
            return false
        }
        let capacity = EventObservationFrame(taskID: taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = capacity
        let harness = makeSUT(taskID: taskID, fixtures: fixtures)
        harness.sut.didAppear()
        harness.tasksSubject.send([running])
        await waitUntil { attempts.value == 1 && harness.sut.observationFrames[taskID] == capacity }
        #expect(attempts.value == 1 && harness.sut.observationFrames[taskID] == capacity)

        // when — the person uses the still-offered manual action.
        harness.sut.didRequestObservation(.rebaseWindow, taskID: taskID)

        // then
        #expect(attempts.value == 2)
        #expect(!harness.sut.isRecoveringActivity(taskID))
        #expect(harness.sut.observationFrames[taskID]?.history.availableActions.contains(.rebaseWindow) == true)
        harness.sut.didDisappear()
    }

    @Test func givenHealthySameSourceReplacement_whenANewCapacityFailureArrives_thenASecondRecoveryIsAllowed() async {
        // given
        let taskID = "recovery-after-healthy"
        let fixtures = Fixtures()
        let running = task(id: taskID, status: "running")
        fixtures.detailBox.value = running
        let attempts = Box(0)
        fixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { attempts.value += 1; return true }
            return false
        }
        let original = EventObservationFrame(taskID: taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = original
        let harness = makeSUT(taskID: taskID, fixtures: fixtures)
        harness.sut.didAppear()
        harness.tasksSubject.send([running])
        await waitUntil { attempts.value == 1 && harness.sut.isRecoveringActivity(taskID) }
        #expect(attempts.value == 1 && harness.sut.isRecoveringActivity(taskID))

        // when — a fully caught-up replacement advances the window within the same source.
        let healthy = EventObservationFrame(taskID: taskID,
            scope: EventObservationScope(sessionID: original.scope.sessionID, sourceID: original.scope.sourceID, windowID: UUID()),
            revision: 2, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        fixtures.observationBox.value = healthy
        harness.observationSubject.send(healthy)
        await waitUntil { harness.sut.observationFrames[taskID] == healthy && !harness.sut.isRecoveringActivity(taskID) }
        #expect(harness.sut.observationFrames[taskID] == healthy && !harness.sut.isRecoveringActivity(taskID))
        let laterFailure = EventObservationFrame(taskID: taskID,
            scope: EventObservationScope(sessionID: healthy.scope.sessionID, sourceID: healthy.scope.sourceID, windowID: UUID()),
            revision: 3, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = laterFailure
        harness.observationSubject.send(laterFailure)

        // then
        await waitUntil { attempts.value == 2 && harness.sut.isRecoveringActivity(taskID) }
        #expect(attempts.value == 2)
        harness.sut.didDisappear()
    }

    @Test func givenTerminalTaskOrSourceChangePending_whenObservationOffersRecoveryActions_thenNoAutomaticRequestIsMade() async {
        // given — terminal status with a capacity action.
        let taskID = "terminal-recovery"
        let terminalFixtures = Fixtures()
        let terminal = task(id: taskID, status: "completed")
        terminalFixtures.detailBox.value = terminal
        let terminalCalls = Box(0)
        terminalFixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { terminalCalls.value += 1 }
            return true
        }
        let capacity = EventObservationFrame(taskID: taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        terminalFixtures.observationBox.value = capacity
        let terminalHarness = makeSUT(taskID: taskID, fixtures: terminalFixtures)
        terminalHarness.sut.didAppear()
        terminalHarness.tasksSubject.send([terminal])
        await waitUntil { terminalHarness.sut.observationFrames[taskID] == capacity }
        #expect(terminalHarness.sut.observationFrames[taskID] == capacity)
        #expect(terminalCalls.value == 0)
        terminalHarness.sut.didDisappear()

        // when — a running task has an explicit new-source action, which remains manual.
        let pendingFixtures = Fixtures()
        let running = task(id: "source-pending", status: "running")
        pendingFixtures.detailBox.value = running
        let pendingCalls = Box(0)
        pendingFixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { pendingCalls.value += 1 }
            return true
        }
        let sourcePending = EventObservationFrame(taskID: running.taskID,
            scope: FeatureObservationFixture.scope, revision: 1,
            history: .init(reasons: [.capacity], currentness: .sourceChangePending, availableActions: [.adoptCurrentSource]))
        pendingFixtures.observationBox.value = sourcePending
        let pendingHarness = makeSUT(taskID: running.taskID, fixtures: pendingFixtures)
        pendingHarness.sut.didAppear()
        pendingHarness.tasksSubject.send([running])

        // then
        await waitUntil { pendingHarness.sut.observationFrames[running.taskID] == sourcePending }
        #expect(pendingHarness.sut.observationFrames[running.taskID] == sourcePending)
        #expect(pendingCalls.value == 0)
        #expect(pendingHarness.sut.observationFrames[running.taskID]?.history.availableActions.contains(.adoptCurrentSource) == true)
        pendingHarness.sut.didDisappear()
    }

    @Test func givenTaskFinishesAfterRecoveryIsScheduled_whenDeferredAdmissionRuns_thenNoAutomaticRequestIsMade() async {
        // given
        let taskID = "finished-before-admission"
        let fixtures = Fixtures()
        let running = task(id: taskID, status: "running")
        let completed = task(id: taskID, status: "completed")
        fixtures.detailBox.value = running
        let initial = EventObservationFrame(taskID: taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        fixtures.observationBox.value = initial
        let attempts = Box(0)
        fixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { attempts.value += 1 }
            return true
        }
        let harness = makeSUT(taskID: taskID, fixtures: fixtures)
        harness.sut.didAppear()
        harness.tasksSubject.send([running])
        await waitUntil { harness.sut.currentTaskID == taskID && harness.sut.observationFrames[taskID] == initial }
        #expect(harness.sut.currentTaskID == taskID && harness.sut.observationFrames[taskID] == initial)

        // when — apply schedules admission synchronously; status changes before the MainActor task runs.
        let capacity = EventObservationFrame(taskID: taskID, scope: initial.scope,
            revision: 2, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = capacity
        harness.sut.applyObservation(capacity, for: taskID)
        fixtures.detailBox.value = completed

        // then
        await waitUntil { harness.sut.activityRecoveryTasks[taskID] == nil }
        #expect(harness.sut.activityRecoveryTasks[taskID] == nil)
        #expect(harness.sut.observationFrames[taskID] == capacity)
        #expect(attempts.value == 0)
        harness.sut.didDisappear()
    }

    @Test func givenAcceptedRecovery_whenTaskDetailDisappears_thenPendingClearsAndLateFailureCannotRequestAgain() async {
        // given
        let taskID = "disappeared-during-recovery"
        let fixtures = Fixtures()
        let running = task(id: taskID, status: "running")
        fixtures.detailBox.value = running
        let attempts = Box(0)
        fixtures.requestObservationEffect.value = { action, _, _ in
            if action == .rebaseWindow { attempts.value += 1; return true }
            return false
        }
        let capacity = EventObservationFrame(taskID: taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = capacity
        let harness = makeSUT(taskID: taskID, fixtures: fixtures)
        harness.sut.didAppear()
        harness.tasksSubject.send([running])
        await waitUntil { attempts.value == 1 && harness.sut.isRecoveringActivity(taskID) }
        #expect(attempts.value == 1 && harness.sut.isRecoveringActivity(taskID))

        // when — teardown retires the pending UI, then a late failure frame arrives.
        harness.sut.didDisappear()
        let lateFailure = EventObservationFrame(taskID: taskID,
            scope: EventObservationScope(sessionID: capacity.scope.sessionID, sourceID: capacity.scope.sourceID, windowID: UUID()),
            revision: 2, history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        fixtures.observationBox.value = lateFailure
        harness.sut.applyObservation(lateFailure, for: taskID)

        // then
        #expect(!harness.sut.isRecoveringActivity(taskID))
        #expect(!harness.sut.timelineModel.history.isLoading)
        #expect(attempts.value == 1)
    }
}
