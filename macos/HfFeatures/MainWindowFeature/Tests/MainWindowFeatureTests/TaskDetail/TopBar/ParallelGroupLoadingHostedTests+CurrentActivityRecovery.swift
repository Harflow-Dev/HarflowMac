import AppKit
import Combine
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import SwiftUI
import Testing

// MARK: - ParallelGroupLoadingHostedTests current activity recovery

@MainActor
extension ParallelGroupLoadingHostedTests {
    /// Mounts the production VM and lane view; observation input is supplied at the existing use-case boundary.
    @Test(arguments: [ColorScheme.light, .dark])
    func givenRunningCurrentMember_whenHostedRecoveryCompletes_thenOlderSourceAdoptionRemainsManual(scheme: ColorScheme) async throws {
        // given
        let tests = ParallelVMTests()
        let listing = CurrentValueSubject<[TaskInfo], Never>([])
        let harness = tests.makeSUT(tasksPublisher: listing.eraseToAnyPublisher())
        let older = tests.task(id: "hosted-older", status: "completed", startedAt: Date(timeIntervalSince1970: 0))
        let current = tests.task(id: "hosted-current", status: "running",
            startedAt: Date(timeIntervalSince1970: 1), parentTaskID: older.taskID)
        let olderSubject = PassthroughSubject<[TimelineItem], Never>()
        let currentSubject = PassthroughSubject<[TimelineItem], Never>()
        let initialOlder = EventObservationFrame(taskID: older.taskID, scope: FeatureObservationFixture.scope,
            revision: 1, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        let initialCurrent = EventObservationFrame(taskID: current.taskID,
            scope: EventObservationScope(sessionID: UUID(), sourceID: UUID(), windowID: UUID()),
            revision: 1, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        configureRecoveryMembers(harness, members: [(older, olderSubject, initialOlder), (current, currentSubject, initialCurrent)])
        let fixture = RedesignHost(ParallelView(harness.sut, initiallyPrepared: true)
            .environment(\.hfReduceMotionOverride, true), size: CGSize(width: 1000, height: 620), appearance: scheme)
        defer { fixture.close(); harness.sut.didDisappear() }
        NSApp.activate(ignoringOtherApps: true)
        fixture.window.makeKeyAndOrderFront(nil)
        await waitUntil { NSApp.isActive && fixture.window.isKeyWindow }
        try #require(NSApp.isActive && fixture.window.isKeyWindow)
        listing.send([older, current])
        await fixture.settle { harness.sut.columns.first?.task.taskID == current.taskID && harness.sut.isPresentationSettled }
        try #require(harness.sut.columns.first?.task.taskID == current.taskID && harness.sut.isPresentationSettled)
        #expect(harness.requestObservationCallsBox.value.isEmpty)

        // when — a public observation update reaches the mounted production VM, without pressing a recovery action.
        let capacity = EventObservationFrame(taskID: current.taskID, scope: initialCurrent.scope, revision: 2,
            history: .init(reasons: [.capacity], currentness: .current, availableActions: [.rebaseWindow]))
        harness.observationBox.value[current.taskID] = capacity
        currentSubject.send(capacity.items)
        await fixture.settle { harness.requestObservationCallsBox.value == [current.taskID] && harness.sut.columns.first?.isLoading == true }
        #expect(harness.requestObservationCallsBox.value == [current.taskID])
        #expect(harness.sut.columns.first?.isLoading == true)
        verify(harness.useCase).requestObservation(.value(.rebaseWindow), for: .value(current.taskID), scope: .value(capacity.scope)).called(1)
        #expect(fixture.element("Load current activity") == nil)

        let pendingOlder = EventObservationFrame(taskID: older.taskID,
            scope: EventObservationScope(sessionID: initialOlder.scope.sessionID, sourceID: UUID(), windowID: UUID()),
            revision: 2, history: .init(currentness: .sourceChangePending, availableActions: [.adoptCurrentSource]))
        harness.observationBox.value[older.taskID] = pendingOlder
        olderSubject.send(pendingOlder.items)
        await fixture.settle { harness.sut.observationFrames[older.taskID] == pendingOlder }
        try #require(harness.sut.observationFrames[older.taskID] == pendingOlder)
        let healthy = EventObservationFrame(taskID: current.taskID,
            scope: EventObservationScope(sessionID: capacity.scope.sessionID, sourceID: capacity.scope.sourceID, windowID: UUID()),
            revision: 3, history: .init(caughtUp: true, forwardDrained: true, currentness: .current))
        harness.observationBox.value[current.taskID] = healthy
        currentSubject.send(healthy.items)
        await fixture.settle {
            harness.sut.columns.first?.isLoading == false && harness.sut.isPresentationSettled
                && fixture.element("Load current activity") != nil
        }

        // then — the actual native lane retains the older source boundary and its explicit action.
        try #require(harness.sut.columns.first?.isLoading == false && harness.sut.isPresentationSettled)
        #expect(harness.sut.observationFrames[current.taskID] == healthy)
        #expect(harness.requestObservationCallsBox.value == [current.taskID])
        verify(harness.useCase).requestObservation(.any, for: .value(older.taskID), scope: .any).called(0)
        let notice = try #require(harness.sut.columns.first?.cachedHistoryNotice)
        #expect(fixture.hasElement(containing: notice))
        let adopt = try #require(fixture.element("Load current activity"))
        #expect(fixture.press(adopt))
        // AX press dispatches the manual action synchronously; the fixture refuses adoption and retains its frame.
        verify(harness.useCase).requestObservation(.value(.adoptCurrentSource), for: .value(older.taskID), scope: .value(pendingOlder.scope)).called(1)
        #expect(harness.requestObservationCallsBox.value == [current.taskID])
    }

    private func configureRecoveryMembers(_ harness: ParallelVMTests.SUT,
                                          members: [(TaskInfo, PassthroughSubject<[TimelineItem], Never>, EventObservationFrame)]) {
        for (task, subject, frame) in members {
            harness.tasksBox.value[task.taskID] = task
            harness.availabilityBox.value[task.taskID] = .available
            harness.itemSubjectsBox.value[task.taskID] = subject
            harness.observationBox.value[task.taskID] = frame
        }
    }
}
