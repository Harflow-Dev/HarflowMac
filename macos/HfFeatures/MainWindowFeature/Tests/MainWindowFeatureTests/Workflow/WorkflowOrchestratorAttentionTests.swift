import Foundation
@testable import HfRepository
import HfUI
@testable import MainWindowFeature
import Mockable
import MonitorCore
import Testing

struct WorkflowOrchestratorAttentionTests {
    @Test(arguments: [0, -1])
    func givenNoPositiveApprovalCount_whenProjected_thenNoAttention(count: Int) {
        // given / when
        let attention = WorkflowOrchestratorAttention.make(run: run(pendingCount: count))
        // then
        #expect(attention == .none)
    }

    @Test func givenPendingApproval_whenProjected_thenRunCueKeepsExecutionMetadata() {
        // given
        let model = run(pendingCount: 2)
        let original = model.raw
        // when
        let attention = WorkflowOrchestratorAttention.make(run: model)
        // then
        #expect(attention == .runNeedsYou)
        #expect(attention.label == "Run needs you")
        #expect(!attention.replacesRunningMetadata)
        #expect(model.raw == original)
        #expect(WorkflowStandaloneActivity.statuses(run: model.raw)[WorkflowStandalone.orchestratorID] == "running")
    }

    @Test(arguments: [
        "classifying", "queued_boundary", "turn_reserved", "discussing", "dismiss_pending_settlement",
        "dismissing", "dismissed", "expired", "stale", "command_refused"
    ])
    func givenOtherHeldEpisode_whenProjected_thenDoesNotInventCallerWait(state: String) {
        // given / when
        let attention = WorkflowOrchestratorAttention.make(run: run(state: state, hold: true))
        // then
        #expect(attention == .none)
    }

    @Test func givenExplicitHeldCallerWaitAndApproval_whenProjected_thenCallerWaitWins() {
        // given / when
        let attention = WorkflowOrchestratorAttention.make(run: run(pendingCount: 1, state: "awaiting_caller", hold: true))
        // then
        #expect(attention == .needsYou)
        #expect(attention.label == "Needs you")
        #expect(attention.replacesRunningMetadata)
    }

    @Test func givenAwaitingStateWithoutHold_whenProjected_thenNoCallerWait() {
        // given / when / then
        #expect(WorkflowOrchestratorAttention.make(run: run(state: "awaiting_caller", hold: false)) == .none)
    }

    @Test func givenCurrentObservationOverridesSummary_whenProjected_thenUsesBothPositiveAndNegativeEvidence() {
        // given
        let waiting = run(state: "awaiting_caller", hold: true)
        let discussing = run(state: "discussing", hold: true)
        // when / then
        #expect(WorkflowOrchestratorAttention.make(run: waiting, awaitingCaller: false) == .none)
        #expect(WorkflowOrchestratorAttention.make(run: discussing, awaitingCaller: true) == .needsYou)
        #expect(WorkflowOrchestratorAttention.make(run: run(pendingCount: 1), awaitingCaller: false) == .runNeedsYou)
    }

    @Test(arguments: ["completed", "cancelled", "cancelling", "failed", "blocked", "timed_out", "succeeded"])
    func givenTerminalRunWithOldEvidence_whenProjected_thenCueIsRemoved(status: String) {
        // given / when / then
        #expect(WorkflowOrchestratorAttention.make(
            run: run(status: status, pendingCount: 1, state: "awaiting_caller", hold: true), awaitingCaller: true
        ) == .none)
    }

    @Test func givenBuilderWithPendingApproval_whenProjected_thenNoOrchestratorCue() {
        // given
        var raw = run(pendingCount: 1, state: "awaiting_caller", hold: true).raw
        raw["kind"] = .string("builder")
        // when / then
        #expect(WorkflowOrchestratorAttention.make(run: WorkflowRunModel(raw: raw), awaitingCaller: true) == .none)
    }

    @Test func givenOptInWithoutRequests_whenProjected_thenNoAttention() {
        // given
        var raw = run().raw
        raw["approval_summary"] = nil
        raw["settings"] = .object(["caller_approvals": .bool(true)])
        // when / then
        #expect(WorkflowOrchestratorAttention.make(run: WorkflowRunModel(raw: raw)) == .none)
    }

    private func run(status: String = "running", pendingCount: Int = 0, state: String? = nil, hold: Bool = false) -> WorkflowRunModel {
        var raw: [String: JSONValue] = [
            "workflow_run_id": .string("attention-run"), "root_workflow_run_id": .string("attention-run"),
            "kind": .string("workflow"), "status": .string(status),
            "approval_summary": .object(["pending_count": .number(Double(pendingCount))]),
            "activations": .array([.object([
                "id": .string("decision"), "role": .string("orchestrator"), "status": .string("running"),
                "tasks": .array([.object(["task_id": .string("orchestrator-task"), "status": .string("running")])])
            ])])
        ]
        if let state { raw["steering_summary"] = .object(["state": .string(state), "hold": .bool(hold)]) }
        return WorkflowRunModel(raw: raw)
    }
}

@MainActor
struct WorkflowOrchestratorAttentionObservationTests {
    @Test(arguments: [true, false])
    func givenMatchingCurrentObservation_whenProjected_thenOverridesSummary(waiting: Bool) throws {
        // given
        let harness = try makeHarness(observationWaiting: waiting, current: true)
        defer { harness.sut.didDisappear() }
        // when / then
        #expect(harness.sut.orchestratorAttention == (waiting ? .needsYou : .none))
    }

    @Test(arguments: [true, false])
    func givenStaleObservation_whenProjected_thenFallsBackToSummaryUnlessRevalidatingPositive(revalidating: Bool) throws {
        // given
        let harness = try makeHarness(observationWaiting: true, current: false, summaryWaiting: false)
        defer { harness.sut.didDisappear() }
        harness.sut.steeringDisplay.isRevalidating = revalidating
        // when / then
        #expect(harness.sut.orchestratorAttention == (revalidating ? .needsYou : .none))
    }

    @Test func givenChangedRunOrRuntime_whenProjected_thenOldObservationCannotSupplyCue() throws {
        // given
        let harness = try makeHarness(observationWaiting: true, current: true, summaryWaiting: false)
        defer { harness.sut.didDisappear() }
        #expect(harness.sut.orchestratorAttention == .needsYou)
        // when: the captured run context no longer matches.
        harness.sut.steeringDisplay.run = WorkflowRunModel(raw: ["workflow_run_id": .string("other")])
        // then
        #expect(harness.sut.orchestratorAttention == .none)
        // when: context matches again but the runtime has changed.
        harness.sut.steeringDisplay.run = harness.sut.selectedRun
        #expect(harness.sut.orchestratorAttention == .needsYou)
        harness.runtimeBox.value = QualificationRuntimeToken(client: CtlClient(executable: "/fixture/other-ctl", environment: [:]))
        // then
        #expect(try harness.useCase.activityRuntime() == harness.runtimeBox.value)
        #expect(harness.sut.orchestratorAttention == .none)
    }

    @Test func givenWorkerCue_whenSizingStandaloneRow_thenExtraLineHasReservedHeight() {
        // given / when / then
        #expect(WorkflowStandaloneLayout.height(for: .runNeedsYou) > WorkflowStandaloneLayout.height)
        #expect(WorkflowStandaloneLayout.additionalHeight(for: .runNeedsYou) >= HfRadius.Metrics.spacing20)
        #expect(WorkflowStandaloneLayout.height(for: .needsYou) == WorkflowStandaloneLayout.height)
    }

    private func makeHarness(observationWaiting: Bool, current: Bool, summaryWaiting: Bool = true) throws
        -> (sut: WorkflowVM, useCase: MockWorkflowUseCase, runtimeBox: RuntimeBox) {
        let runtime = QualificationRuntimeToken(client: CtlClient(executable: "/fixture/ctl", environment: [:]))
        let runtimeBox = RuntimeBox(runtime)
        let harness = WorkflowTests().makeVM(runtimeProvider: { runtimeBox.value })
        let root = WorkflowSteeringTestFixtures.rootRunID
        let run = WorkflowRunModel(raw: [
            "workflow_run_id": .string(root), "root_workflow_run_id": .string(root),
            "kind": .string("workflow"), "status": .string("running"),
            "steering_summary": .object(["state": .string(summaryWaiting ? "awaiting_caller" : "discussing"), "hold": .bool(true)])
        ])
        harness.sut.selectedRun = run
        let status = try WorkflowSteeringTestFixtures.status(state: observationWaiting ? "awaiting_caller" : "discussing", held: true)
        harness.sut.steeringDisplay = WorkflowSteeringDisplay(
            observation: WorkflowSteeringObservation(status: status, runtime: runtime, generation: 0, readOrdinal: 1, id: UUID()), run: run
        )
        given(harness.useCase).isSteeringCurrent(.any).willReturn(current)
        return (harness.sut, harness.useCase, runtimeBox)
    }
}

/// Mutable runtime read by a `willProduce` closure registered once (Mockable re-stubbing is unreliable).
final class RuntimeBox: @unchecked Sendable {
    var value: QualificationRuntimeToken
    init(_ value: QualificationRuntimeToken) { self.value = value }
}
