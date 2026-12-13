import AppKit
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import SwiftUI
import Testing

@MainActor @Suite(.serialized, .accessibilityEnhancedUI)
struct WorkflowOrchestratorAttentionHostedTests {
    @Test(arguments: [false, true], [ColorScheme.light, .dark])
    func givenAttentionRun_whenHostedAtMinimum_thenCueFitsAndOwnershipStaysExact(waiting: Bool, appearance: ColorScheme) async throws {
        // given
        let root = WorkflowSteeringTestFixtures.rootRunID
        let history = try WorkflowSteeringTestFixtures.history(items: [
            WorkflowSteeringTestFixtures.historyItem(sequence: 2, kind: "final_captured", episodeID: WorkflowSteeringTestFixtures.episodeID,
                                                     turnID: WorkflowSteeringTestFixtures.turnID, text: "Which release channel should I use?"),
            WorkflowSteeringTestFixtures.historyItem(sequence: 3, kind: "classified", turnID: WorkflowSteeringTestFixtures.turnID, outcome: "conversation")
        ])
        let endpoint = try WorkflowSteeringHostedEndpoint(
            rootID: root, status: WorkflowSteeringTestFixtures.status(state: waiting ? "awaiting_caller" : "discussing", held: waiting,
                                                                     eligibleActions: waiting ? ["reply", "dismiss"] : ["open"]), history: history
        )
        let selection = SteeringHostedRuntimeSelection(client: CtlClient(executable: "/fixture/ctl", environment: [:], runner: endpoint))
        let tooling = MockToolEnvironmentRepository()
        given(tooling).ctl().willProduce { .success(selection.client) }
        let (vm, _, _, _) = makeSteeringVM(repository: WorkflowSteeringRepositoryImpl(tooling: tooling), runtimeSelection: selection)
        defer { vm.didDisappear() }
        let raw = run(root: root, waiting: waiting)
        vm.selectedRun = WorkflowRunModel(raw: raw)
        vm.selectedNodeID = waiting ? WorkflowStandalone.orchestratorID : nil
        vm.runSidebar = WorkflowRunSidebarPresentation.build(run: raw, nodeID: vm.selectedNodeID, attemptID: nil)
        vm.didSubscribe = true
        let request = approvalCaptureRequest(owner: "monitor", id: "worker-approval", taskID: "worker-task", command: "swift build",
                                             workflowMetadata: ["root_workflow_run_id": root, "workflow_run_id": root,
                                                                "workflow_execution_id": "worker-execution", "workflow_node_id": "worker"])
        let approvals = CallerApprovalCaptureFake(requests: waiting ? [] : [request])
        let scratch = ScratchDefaults(label: "orchestrator-attention-\(UUID().uuidString)")
        scratch.defaults.set("Graph", forKey: "workflowViewMode")
        defer { scratch.remove() }
        let size = CGSize(width: 1000, height: 620)
        let fixture = RedesignHost(
            WorkflowView(vm)
.defaultAppStorage(scratch.defaults)
                .environment(\.callerApprovalUseCaseOverride, { approvals })
.preferredColorScheme(appearance), size: size, appearance: appearance
        )
        defer { fixture.close() }
        if waiting { vm.startSteeringObservation() }

        // when
        let cue = waiting ? "Needs you" : "Run needs you"
        let cardLabel = waiting ? "Orchestrator, selected, Needs you" : "Orchestrator, running, Run needs you"
        await fixture.settle { fixture.element(cardLabel) != nil && fixture.element(Self.cueIdentifier) != nil }

        // then: both the explicit accessibility label and visible cue are present inside the card and window.
        try assertCueFits(fixture, cardLabel: cardLabel, cue: cue)
        if waiting {
            await fixture.settle {
                fixture.element("workflow-steering-dismiss") != nil
                    && fixture.element("Orchestrator: Which release channel should I use?") != nil
            }
            #expect(fixture.element("workflow-steering-dismiss") != nil)
            #expect(MessageBoxTranscriptStyleHostedTests.editableField(in: fixture) != nil)
            #expect(fixture.element("Orchestrator is choosing the next node…") == nil)
            #expect(fixture.element("Deciding") == nil)
        } else {
            await fixture.settle { fixture.element("approval-approve-worker-approval") != nil }
            #expect(fixture.element("Deciding") != nil, "Worker approval retains the orchestrator's running metadata")
            #expect(fixture.element("approval-approve-worker-approval") != nil)
            #expect(fixture.element("approval-reject-worker-approval") != nil)
            #expect(approvals.request.taskID == "worker-task")
            #expect(approvals.responseCount == 0, "The cue grants no approval or command action")
        }
        try await capture(fixture, waiting: waiting, appearance: appearance, size: size)
    }

    @Test func givenChoosingSummary_whenCallerWaitArrives_thenSuppressesStaleActivityAndRetainsDecision() async throws {
        // given: mount the changed summary directly; the selected orchestrator pane hides it in the full screen.
        let harness = WorkflowTests().makeVM()
        let vm = harness.sut
        defer { vm.didDisappear() }
        var raw = run(root: WorkflowSteeringTestFixtures.rootRunID, waiting: false)
        raw["decisions"] = .array([.object(["reason": .string("The worker finished its review.")])])
        vm.selectedRun = WorkflowRunModel(raw: raw)
        let fixture = RedesignHost(WorkflowRunStatus(viewModel: vm), size: CGSize(width: 600, height: 160))
        defer { fixture.close() }
        await fixture.settle { fixture.element("Orchestrator is choosing the next node…") != nil }
        #expect(fixture.element("Orchestrator is choosing the next node…") != nil)

        // when: the activation remains running, but explicit caller-wait evidence arrives.
        raw["steering_summary"] = .object(["state": .string("awaiting_caller"), "hold": .bool(true)])
        vm.selectedRun = WorkflowRunModel(raw: raw)
        await fixture.settle { fixture.element("The worker finished its review.") != nil }

        // then: durable decision history remains; only the stale activity claim disappears.
        #expect(fixture.element("Orchestrator is choosing the next node…") == nil)
        #expect(fixture.element("The worker finished its review.") != nil)
        #expect(fixture.element("Show more") != nil)
    }

    /// The cue is looked up by identifier: the run status badge and sidebar rows show the same words.
    private static let cueIdentifier = "workflow-orchestrator-attention-cue"

    private func assertCueFits(_ fixture: RedesignHost, cardLabel: String, cue: String) throws {
        let card = try #require(fixture.element(cardLabel))
        let cueElement = try #require(fixture.element(Self.cueIdentifier))
        #expect(fixture.string(cueElement, "accessibilityLabel") == cue)
        let cardFrame = try #require(fixture.frame(card))
        let cueFrame = try #require(fixture.frame(cueElement))
        #expect(cardFrame.insetBy(dx: -1, dy: -1).contains(cueFrame))
        #expect(fixture.window.contentLayoutRect.contains(cardFrame))
    }

    private func run(root: String, waiting: Bool) -> [String: JSONValue] {
        [
            "workflow_run_id": .string(root), "root_workflow_run_id": .string(root), "kind": .string("workflow"),
            "name": .string("Release review"), "status": .string("running"),
            "definition": .object(["orchestrator": .object(["backend": .string("codex")]), "nodes": .array([
                .object(["id": .string("worker"), "type": .string("agent"), "title": .string("Review"), "agent": .object(["backend": .string("codex")])])
            ])]),
            "approval_summary": .object(["pending_count": .number(waiting ? 0 : 1)]),
            "steering_summary": .object(["state": .string(waiting ? "awaiting_caller" : "discussing"), "hold": .bool(waiting)]),
            "activations": .array([
                .object(["id": .string("orchestrator-execution"), "role": .string("orchestrator"), "status": .string("running"),
                         "tasks": .array([.object(["task_id": .string("orchestrator-task"), "status": .string("running")])])]),
                .object(["id": .string("worker-execution"), "role": .string("node"), "node_id": .string("worker"), "status": .string("running"),
                         "tasks": .array([.object(["task_id": .string("worker-task"), "status": .string("running")])])])
            ])
        ]
    }

    private func capture(_ fixture: RedesignHost, waiting: Bool, appearance: ColorScheme, size: CGSize) async throws {
        guard let directory = HostedCaptureEvidence.directory("HARFLOW_ORCHESTRATOR_ATTENTION_CAPTURE_DIR") else { return }
        await HostedCaptureEvidence.prepare(fixture.window, dark: appearance == .dark)
        let state = waiting ? "orchestrator-attention-waiting" : "orchestrator-attention-minimum"
        try await HostedCaptureEvidence.record(
            directory: directory, subject: .init(suite: "orchestrator-attention", state: state, dark: appearance == .dark, size: size,
                                                design: .init(route: "workflow-run/" + state,
                                                              file: "v2/scripts/states-orchestrator-attention.js", commit: "dbb933a")),
            window: fixture.window, host: fixture.host
        )
    }
}
